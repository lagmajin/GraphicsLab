#include <cuda_runtime.h>

// The caller keeps both denoised images and the ping-pong history on device.
// Input motion is current-to-previous pixel displacement and confidence.
__device__ int edge(int x, int n) {
    return n == 1 ? 0 : x < 0 ? 1 : x == n ? n - 2 : x; // BORDER_REFLECT_101
}
__device__ float current(const float* a, const float* b, int i) {
    return b ? .5f*a[i] + .5f*b[i] : a[i];
}

__global__ void resolve(const float* color, const float* guided, const float* motion,
                        const float* old, float* dst, int w, int h) {
    int x = blockIdx.x*blockDim.x + threadIdx.x;
    int y = blockIdx.y*blockDim.y + threadIdx.y;
    if (x >= w || y >= h) return;
    int p = 3*(y*w+x);
    float u = x, v = y, confidence = 0;
    if (old) {
        u += motion[p]; v += motion[p+1]; confidence = motion[p+2];
    }
    if (!(confidence > 0 && u >= 0 && u <= w-1 && v >= 0 && v <= h-1)) {
        for (int c=0;c<3;c++) dst[p+c] = current(color,guided,p+c);
        return;
    }
    // Match OpenCV INTER_LINEAR's 32 phases and replicated boundary taps.
    int qx = __float2int_rn(u*32), qy = __float2int_rn(v*32);
    int x0 = qx>>5, y0 = qy>>5, x1 = min(w-1,x0+1), y1 = min(h-1,y0+1);
    float fx = (qx&31)/32.f, fy = (qy&31)/32.f;
    float diff = 0, now[3], clipped[3];
    #pragma unroll
    for (int c=0;c<3;c++) {
        float a = old[3*(y0*w+x0)+c]*(1-fx)*(1-fy) + old[3*(y0*w+x1)+c]*fx*(1-fy)
                + old[3*(y1*w+x0)+c]*(1-fx)*fy + old[3*(y1*w+x1)+c]*fx*fy;
        now[c] = current(color,guided,p+c);
        diff += fabsf(log1pf(fmaxf(0,now[c])) - log1pf(fmaxf(0,a)));
        double sum = 0, sq = 0;
        #pragma unroll
        for (int j=-1;j<=1;j++) {
            #pragma unroll
            for (int i=-1;i<=1;i++) {
                float b = current(color,guided,3*(edge(y+j,h)*w+edge(x+i,w))+c);
                sum += b; sq += b*b;
            }
        }
        float mean = float(sum/9), var = float(sq/9) - mean*mean;
        float limit = 1.5f*sqrtf(fmaxf(0,var)) + .01f;
        clipped[c] = fminf(mean+limit, fmaxf(mean-limit,a));
    }
    float d = diff/(3*.18f);
    float weight = .72f*fmaxf(1.e-8f,confidence)*expf(-d*d);
    for (int c=0;c<3;c++) dst[p+c] = now[c]+weight*(clipped[c]-now[c]);
}

extern "C" __declspec(dllexport) int temporalResolve(const float* color, const float* guided,
    const float* motion, const float* old, float* dst, int w, int h) {
    cudaPointerAttributes attr{};
    auto err = cudaPointerGetAttributes(&attr, color);
    if (err != cudaSuccess) return err;
    if (attr.type != cudaMemoryTypeDevice && attr.type != cudaMemoryTypeManaged)
        return cudaErrorInvalidDevicePointer;
    int previous;
    if ((err=cudaGetDevice(&previous)) != cudaSuccess) return err;
    if ((err=cudaSetDevice(attr.device)) != cudaSuccess) return err;
    resolve<<<dim3((w+15)/16,(h+15)/16),dim3(16,16)>>>(color,guided,motion,old,dst,w,h);
    err = cudaGetLastError();
    if (err == cudaSuccess) err = cudaStreamSynchronize(nullptr);
    cudaSetDevice(previous);
    return err;
}

// Branch modes: 0 optical/specular, 1 transmission, 2 reflection, 3 primary.
// Optical vectors may be CPU Farneback or device LK. Visibility and
// variance rejection use the branch's own history and unfiltered prior frame.
struct Field {
    const float *image,*path,*flow,*glass,*var,*old,*prior,*oldPath,*oldGlass,*oldVar;
    float *out,*residual,*coords;
    int w,h,mode;
};
__device__ int reflect101(int i,int n) {
    if(n==1) return 0;
    while(i<0 || i>=n) i=i<0?-i:2*n-2-i;
    return i;
}
struct Taps {
    int a,b,c,d;
    float p,q,r,s;
    __device__ Taps(float x,float y,int w,int h) {
        int u=__float2int_rn(fminf(w-1,fmaxf(0,x))*32);
        int v=__float2int_rn(fminf(h-1,fmaxf(0,y))*32);
        float fx=(u&31)/32.f,fy=(v&31)/32.f;
        u>>=5; v>>=5;
        a=v*w+u;b=v*w+min(u+1,w-1);
        c=min(v+1,h-1)*w+u;d=c+(b-a);
        p=(1-fx)*(1-fy);q=fx*(1-fy);r=(1-fx)*fy;s=fx*fy;
    }
    __device__ float read(const float* x,int stride) const {
        return x[a*stride]*p+x[b*stride]*q+x[c*stride]*r+x[d*stride]*s;
    }
    __device__ bool background(const float* x) const {
        return (!p || x[3*a+2]<0) && (!q || x[3*b+2]<0)
            && (!r || x[3*c+2]<0) && (!s || x[3*d+2]<0);
    }
};
__global__ void prepareField(Field f) {
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=f.w*f.h) return;
    float key=f.path?f.path[i*3+2]:-1;
    bool fallback=f.mode==1 && key==0 && f.glass[i]>0;
    bool tracked=key>=0 && !fallback;
    const float* vec=(tracked || f.mode==2)?f.path+i*3:f.flow+i*4;
    float x=i%f.w+vec[0],y=i/f.w+vec[1];
    bool valid=x>=0 && y>=0 && x<=f.w-1 && y<=f.h-1;
    Taps t(x,y,f.w,f.h);
    float error=0;
    if(tracked) {
        valid &= key>0;
        error=-logf(fmaxf(1e-8f,key));
    } else if(f.mode==2) valid=false;
    else {
        float dx=vec[0]+t.read(f.flow+2,4),dy=vec[1]+t.read(f.flow+3,4);
        error=dx*dx+dy*dy;
        if(fallback && valid) {
            int x0=int(x),x1=int(ceilf(x)),y0=int(y)*f.w,y1=int(ceilf(y))*f.w;
            float id=f.glass[i];
            valid=error<.25f && f.oldGlass[y0+x0]==id && f.oldGlass[y0+x1]==id
                  && f.oldGlass[y1+x0]==id && f.oldGlass[y1+x1]==id;
        } else if(f.oldPath) valid &= t.background(f.oldPath);
    }
    f.coords[4*i]=x; f.coords[4*i+1]=y;
    f.coords[4*i+2]=valid?error:-1;
    f.coords[4*i+3]=fallback?-1:tracked?1:0;
    // Invalid pixels still contribute to the local residual statistics.
    if(f.var) {
        float sum=0;
        for(int k=0;k<3;k++)
            sum+=log1pf(fmaxf(f.image[3*i+k],0))-log1pf(fmaxf(t.read(f.prior+k,3),0));
        f.residual[i]=sum/3;
    }
}

__global__ void accumulateField(Field f) {
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=f.w*f.h) return;
    const float* m=f.coords+4*i;
    float error=m[2];
    if(error<0) {
        for(int k=0;k<3;k++) f.out[3*i+k]=f.image[3*i+k];
        return;
    }
    int x=i%f.w,y=i/f.w;
    Taps t(m[0],m[1],f.w,f.h);
    float weight=.72f,tol=.18f;
    if(f.var) {
        float a=sqrtf(f.var[i]),b=sqrtf(t.read(f.oldVar,1));
        float shared=fminf(a,b), stable=shared/(shared+.025f);
        float change=(a-b)/(.02f+.5f*shared);
        error+=fminf(change*change,16);
        float drift=0,mag=0;
        for(int dy=-2;dy<=2;dy++) for(int dx=-2;dx<=2;dx++) {
            float r=f.residual[reflect101(y+dy,f.h)*f.w+reflect101(x+dx,f.w)];
            drift+=r;mag+=fabsf(r);
        }
        drift=fabsf(drift)/25;mag/=25;
        float coherence=drift/(mag+.001f);
        const float* vec=m[3]>0?f.path+i*3:f.flow+i*4;
        float speed=vec[0]*vec[0]+vec[1]*vec[1],noise=(mag-drift)/.04f;
        float motion=fmaxf(speed/(speed+.16f),coherence*coherence)/(1+noise*noise);
        weight+=stable*(.19f-.76f*motion);
        tol+=.12f*stable*(1-motion);
    }
    if(m[3]>0 && f.mode!=3) { weight=fmaxf(weight,.85f);tol=fmaxf(tol,.24f); }
    if(m[3]<0) weight=.6f;
    float diff=0,delta[3];
    for(int k=0;k<3;k++) {
        float now=f.image[3*i+k],old=t.read(f.old+k,3);
        diff+=fabsf(log1pf(fmaxf(now,0))-log1pf(fmaxf(old,0)));
        double sum=0,sq=0;
        for(int v=-1;v<=1;v++) for(int u=-1;u<=1;u++) {
            float z=f.image[3*(edge(y+v,f.h)*f.w+edge(x+u,f.w))+k];
            sum+=z;sq+=z*z;
        }
        float mean=float(sum/9);
        float limit=1.5f*sqrtf(fmaxf(0,float(sq/9)-mean*mean))+.01f;
        delta[k]=fminf(mean+limit,fmaxf(mean-limit,old))-now;
    }
    float d=diff/(3*tol);
    weight*=expf(-error-d*d);
    for(int k=0;k<3;k++) f.out[3*i+k]=f.image[3*i+k]+weight*delta[k];
}

extern "C" __declspec(dllexport) int temporalField(const Field* input) {
    Field f=*input;
    cudaPointerAttributes attr{};
    auto err=cudaPointerGetAttributes(&attr,f.image);
    if(err!=cudaSuccess) return err;
    if(attr.type!=cudaMemoryTypeDevice && attr.type!=cudaMemoryTypeManaged)
        return cudaErrorInvalidDevicePointer;
    int previous;
    if((err=cudaGetDevice(&previous))!=cudaSuccess) return err;
    if((err=cudaSetDevice(attr.device))!=cudaSuccess) return err;
    int blocks=(f.w*f.h+255)/256;
    prepareField<<<blocks,256>>>(f);
    err=cudaGetLastError();
    if(err==cudaSuccess) {
        accumulateField<<<blocks,256>>>(f);
        err=cudaGetLastError();
    }
    if(err==cudaSuccess) err=cudaStreamSynchronize(nullptr);
    cudaSetDevice(previous);
    return err;
}


// Gaussian energy partition with the same reflected border and sigma as split_spatial.
__global__ void partitionGlass(const float* rgb,const float* reflected,const float* color,
    const float* guided,const float* path,float* transmission,float* reflection,int w,int h) {
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=w*h) return;
    float numerator[3]={},denominator[3]={};
    bool active=path[3*i+2]>=0;
    if(active) {
        const float g[]={.27068215f,.21674532f,.11128076f,.03663285f};
        for(int y=-3;y<=3;y++) for(int x=-3;x<=3;x++) {
            int j=3*(reflect101(i/w+y,h)*w+reflect101(i%w+x,w));
            if(path[j+2]<0) continue;
            float scale=g[abs(x)]*g[abs(y)]/(1+fmaxf(0,(rgb[j]+rgb[j+1]+rgb[j+2])/3));
            for(int c=0;c<3;c++){
                numerator[c]+=reflected[j+c]*scale;
                denominator[c]+=rgb[j+c]*scale;
            }
        }
    }
    for(int c=0;c<3;c++){
        int k=3*i+c;
        float value=current(color,guided,k);
        float ratio=fminf(1,fmaxf(0,numerator[c]/fmaxf(1e-8f,denominator[c])));
        reflection[k]=value*ratio;
        transmission[k]=value-reflection[k];
    }
}

__global__ void addBranches(const float* t,const float* r,float* out,int count) {
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i<count) out[i]=t[i]+r[i];
}

// Pyramidal inverse-compositional Lucas-Kanade, one warp per 4-pixel grid point.
// Both directions are solved independently. Only optical fallback consumes them.
__global__ void makeGuide(const float* rgb,float* out,int count) {
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i<count) {
        float y=.2126f*rgb[3*i]+.7152f*rgb[3*i+1]+.0722f*rgb[3*i+2];
        out[i]=fminf(255,255*log1pf(fmaxf(0,y))/logf(17.f));
    }
}
__global__ void reduceGuide(const float* src,float* out,int w,int h) {
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    int width=(w+1)/2;
    if(i>=width*((h+1)/2)) return;
    int x=2*(i%width),y=2*(i/width);
    float sum=0;
    const int g[]={6,4,1};
    for(int v=-2;v<=2;v++) for(int u=-2;u<=2;u++)
        sum+=src[reflect101(y+v,h)*w+reflect101(x+u,w)]*g[abs(u)]*g[abs(v)];
    out[i]=sum/256;
}
__device__ float warpSum(float x) {
    for(int offset=16;offset;offset/=2) x+=__shfl_down_sync(0xffffffff,x,offset);
    return __shfl_sync(0xffffffff,x,0);
}
__global__ void patchFlow(const float* a,const float* b,float* grid,const float* coarse,
                          int w,int h,int cw,int ch) {
    int point=(blockIdx.x*blockDim.x+threadIdx.x)/32,lane=threadIdx.x%32;
    int gw=(w+3)/4,gh=(h+3)/4;
    if(point>=gw*gh) return;
    int x=4*(point%gw),y=4*(point/gw);
    float dx=0,dy=0;
    if(coarse) {
        Taps t(x/8.f,y/8.f,cw,ch);
        dx=2*t.read(coarse,2); dy=2*t.read(coarse+1,2);
    }
    // 224 symmetric taps of a 15x15 patch, excluding the center.
    float gx[7],gy[7],base[7],xx=0,yy=0,xy=0;
    for(int j=0;j<7;j++){
        int k=j*32+lane; k+=k>=112;
        int u=x+k%15-7,v=y+k/15-7;
        int p=min(max(v,1),h-2)*w+min(max(u,1),w-2);
        float mask=(u>0 && u<w-1 && v>0 && v<h-1)?.5f:0;
        gx[j]=mask*(a[p+1]-a[p-1]);gy[j]=mask*(a[p+w]-a[p-w]);
        base[j]=a[p];xx+=gx[j]*gx[j];yy+=gy[j]*gy[j];xy+=gx[j]*gy[j];
    }
    xx=warpSum(xx)+16; yy=warpSum(yy)+16; xy=warpSum(xy);
    float det=fmaxf(xx*yy-xy*xy,1);
    for(int iter=0;iter<4;iter++){
        float xt=0,yt=0;
        for(int j=0;j<7;j++){
            int k=j*32+lane; k+=k>=112;
            Taps tap(x+k%15-7+dx,y+k/15-7+dy,w,h);
            float diff=base[j]-tap.read(b,1);
            xt+=gx[j]*diff;yt+=gy[j]*diff;
        }
        xt=warpSum(xt);yt=warpSum(yt);
        float du=(yy*xt-xy*yt)/det,dv=(xx*yt-xy*xt)/det;
        dx+=fminf(1.5f,fmaxf(-1.5f,du));dy+=fminf(1.5f,fmaxf(-1.5f,dv));
        if(du*du+dv*dv<.0001f) break;
    }
    if(!lane){grid[point*2]=dx;grid[point*2+1]=dy;}
}
__global__ void expandFlow(const float* grid,float* flow,int w,int h,int offset) {
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=w*h) return;
    Taps tap((i%w)*.25f,(i/w)*.25f,(w+3)/4,(h+3)/4);
    flow[4*i+offset]=tap.read(grid,2); flow[4*i+offset+1]=tap.read(grid+1,2);
}

static void solveFlow(const float* a,const float* b,float* flow,float* scratch,int w,int h) {
    if(w<3 || h<3){cudaMemset(flow,0,4*w*h*sizeof(float));return;}
    int ws[5]={w},hs[5]={h},off[5]={0},n=w*h,top=0;
    float* pa=scratch;float* pb=pa+2*n;
    float* grids[]={pb+2*n,pb+3*n};
    makeGuide<<<(n+255)/256,256>>>(a,pa,n);
    makeGuide<<<(n+255)/256,256>>>(b,pb,n);
    while(top<4 && min(ws[top],hs[top])>=32){
        int j=top++;
        ws[top]=(ws[j]+1)/2;hs[top]=(hs[j]+1)/2;
        off[top]=off[j]+ws[j]*hs[j];
        for(int t=0;t<2;t++)
            reduceGuide<<<(ws[top]*hs[top]+255)/256,256>>>((t?pa:pb)+off[j],(t?pa:pb)+off[top],ws[j],hs[j]);
    }
    for(int dir=0;dir<2;dir++) {
        int cw=0,ch=0;
        for(int l=top;l>=0;l--){
            int gw=(ws[l]+3)/4,gh=(hs[l]+3)/4;
            patchFlow<<<(gw*gh+7)/8,256>>>((dir?pb:pa)+off[l],(dir?pa:pb)+off[l],
                grids[l%2],l==top?nullptr:grids[1-l%2],ws[l],hs[l],cw,ch);
            cw=gw;ch=gh;
        }
        expandFlow<<<(n+255)/256,256>>>(grids[0],flow,w,h,2*dir);
    }
}

extern "C" __declspec(dllexport) int glassStage(int stage,int w,int h,
    float* a,float* b,float* c,float* d,float* e,float* f,float* g) {
    cudaPointerAttributes attr{};
    auto err=cudaPointerGetAttributes(&attr,a);
    if(err!=cudaSuccess) return err;
    if(attr.type!=cudaMemoryTypeDevice && attr.type!=cudaMemoryTypeManaged)
        return cudaErrorInvalidDevicePointer;
    int previous;
    if((err=cudaGetDevice(&previous))!=cudaSuccess) return err;
    if((err=cudaSetDevice(attr.device))!=cudaSuccess) return err;
    int n=w*h;
    if(stage==0) partitionGlass<<<(n+255)/256,256>>>(a,b,c,d,e,f,g,w,h);
    else if(stage==1) solveFlow(a,b,c,d,w,h);
    else if(stage==2) addBranches<<<(3*n+255)/256,256>>>(a,b,c,3*n);
    err=cudaGetLastError();
    if(err==cudaSuccess) err=cudaStreamSynchronize(nullptr);
    cudaSetDevice(previous);
    return err;
}
