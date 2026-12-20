// The main draw owns one record per pixel. Only the preceding tile
// prepass reads neighbors, separated from the main draw by a UAV barrier.
static uint3 productStats=0;
static uint productSurface=0;
static bool productPrimary=false;
#ifdef PRODUCT_COUNTS
static uint3 productWork=0;
#endif

uint productAddress(uint2 p) {
  uint width=uint(iResolution.x);
  return UW_OFFSET+UW_GRID_X*UW_GRID_Y*UW_GRID_Z+
         uint(iTweakB.x)*width*uint(iResolution.y)+uint(iTweakB.y)+p.y*width+p.x;
}

#ifdef PRODUCT_TILE
// One prepass invocation owns each tile. The UAV barrier before the main
// draw makes its demand immutable while the next frame's samples are saved.
static float3 tileDemand=.38;
static bool tileValid=false;

uint tileAddress(uint2 tile) {
  uint2 dim=uint2(iResolution.xy);
  return productAddress(uint2(0,dim.y))+tile.y*((dim.x+PRODUCT_TILE-1)/PRODUCT_TILE)+tile.x;
}

void prepareProductTile(uint2 tile) {
  uint2 origin=tile*PRODUCT_TILE;
  if (any(origin>=uint2(iResolution.xy)) || iTweakB.x<1) return;
  uint address=tileAddress(tile);
  float3 sum=0, sq=0;
  float glossy=0, taps=0;
  if (iTime.z>=1) {
    // A stratified 4x4 grid, rotating within the strata. Clamp partial
    // edge tiles to their actual extent without reading the next row.
    uint2 extent=min(uint2(PRODUCT_TILE,PRODUCT_TILE),uint2(iResolution.xy)-origin);
    uint step=PRODUCT_TILE/4;
    uint frame=uint(iTime.z)-1;
    uint2 jitter=uint2(frame%step,(frame/step)%step);
    jitter=min(jitter,extent-1);
    [loop] for (uint i=0;i<16;i++) {
      uint2 offset=uint2(i%4,i/4)*step+jitter;
      if (any(offset>=extent)) continue;
      float4 p=asfloat(g_photonGrid[productAddress(origin+offset)]);
      if (p.w<=0) continue;
      float3 x=log2(1+8*min(p.xyz,1e12));
      sum+=x;
      sq+=x*x;
      glossy+=p.w-1;
      taps++;
    }
  }
  float3 demand=.38;
  if (taps>0) {
    float3 mean=sum/taps;
    float3 variance=max(0,sq/taps-mean*mean);
    demand=saturate(.16+.35*glossy/taps+.78*variance/(variance+.15+.2*mean*mean));
    if (iTime.z>=2) {
      float4 prev=asfloat(g_photonGrid[address]);
      if (prev.w>0) demand=lerp(prev.xyz,demand,.5);
    }
  }
  g_photonGrid[address]=asuint(float4(demand,taps));
}

void productBegin(int bounce, Hit h, Mat m) {
  productPrimary=bounce==0;
  if (productPrimary) {
    float rough=lerp(m.rough,min(m.rough,m.coatRough),m.coat);
    productSurface=asuint(1+(1-rough)*(.35+.65*max(m.metal,m.coat)));
  }
}

void productObserve(uint family, float w) {
  if (productPrimary) productStats[family]=asuint(w);
}

uint productBudget(Mat m, uint family, float spread) {
  // Indirect paths inside a tile can end up on unrelated surfaces.
  uint count=productPrimary ? 1+uint(round(tileDemand[family]*spread*(PRODUCT_CANDIDATES-1))) : 1;
#ifdef PRODUCT_COUNTS
  productWork+=uint3(count,1,productPrimary && tileValid ? 1 : 0);
#endif
  return count;
}
#else
void productBegin(int bounce, Hit h, Mat m) {
  productPrimary=bounce==0;
  if (!productPrimary) return;
  uint id=(hash(uint(h.object)+1)&65535u)|1u;
  float depth=f16tof32(productSurface>>16);
  if ((productSurface&65535u)!=id || abs(h.t-depth)>max(.03,.05*h.t))
    productStats=0;
  productSurface=(f32tof16(min(h.t,65504.0))<<16)|id;
}

// Track the first trial only, including zero contributions. Later trials
// must never determine their own budget. Variance is in compressed flux.
void productObserve(uint family, float w) {
  if (!productPrimary) return;
  uint bits=productStats[family];
  float x=log2(1+8*min(w,1e12));
  float delta=x-f16tof32(bits);
  float mean=f16tof32(bits)+.2*delta;
  float variance=.8*(f16tof32(bits>>16)+.2*delta*delta);
  productStats[family]=max(1u,f32tof16(mean)|(f32tof16(variance)<<16));
}

uint productBudget(Mat m, uint family, float spread) {
  float rough=lerp(m.rough,min(m.rough,m.coatRough),m.coat);
  float glossy=(1-rough)*(.35+.65*max(m.metal,m.coat));
  float demand=spread*(.25+.5*glossy);
  if (productPrimary) {
    uint bits=productStats[family];
    if (bits!=0) {
      float mean=f16tof32(bits);
      float var=f16tof32(bits>>16);
      float noise=var/(var+.15+.2*mean*mean);
      demand=spread*(.16+.35*glossy+.78*noise);
    }
  } else demand*=.45;
  uint count=1+uint(round(saturate(demand)*(PRODUCT_CANDIDATES-1)));
#ifdef PRODUCT_COUNTS
  productWork+=uint3(count,1,productPrimary && productStats[family]!=0 ? 1 : 0);
#endif
  return count;
}
#endif
