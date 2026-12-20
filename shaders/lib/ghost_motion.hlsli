// Each reflection pair owns a separate sensor-space field. The front and
// rear intersections are in lens coordinates (mm), scene positions in metres.
uint2 fgSize() {
  return (uint2(iResolution.xy)+FG_PAIR_SCALE-1)/FG_PAIR_SCALE;
}
uint fgArea() { uint2 n=fgSize(); return n.x*n.y; }

#ifdef FG_RADIUS
static const int fgRad=max(1,(FG_RADIUS+FG_PAIR_SCALE-1)/FG_PAIR_SCALE);
#else
static const int fgRad=FG_PAIR_SCALE>1 ? 1 : 0;
#endif

#ifdef FG_PAGES
// Scratch RGB.w is cleared before PSPhoton. Store the counter, tile masks
// and one-based page numbers here, with no extra transient allocation.
static const uint fgWords=(FG_LAYERS+31)/32;
uint fgTile(uint2 c) { return (c.y>>3)*((fgSize().x+7)>>3)+(c.x>>3); }
uint fgLocal(uint2 c) { return (c.y&7)*8+(c.x&7); }
uint fgMask(uint tile,bool coarse) {
#ifdef FG_FINE_PEAK
  return 2+(tile*2+uint(coarse))*fgWords;
#else
  return 1+tile*fgWords;
#endif
}
uint fgMapStart() {
  uint2 n=(fgSize()+7)/8;
  return fgMask(n.x*n.y,false);
}
// One task per tile/layer. Search the expanded footprint, including the
// filter halo, before allocating. Each directory slot has exactly one writer.
void fgBuildTiles(uint2 cell) {
  uint2 n=fgSize(),tiles=(n+7)/8;
  uint area=fgArea(),count=tiles.x*tiles.y;
  for(uint i=cell.y*n.x+cell.x;i<count*FG_LAYERS;i+=area) {
    uint tile=i%count,k=i/count;
    uint2 start=8*uint2(tile%tiles.x,tile/tiles.x);
    uint2 lo=uint2(max(int2(start)-fgRad,0));
    uint2 hi=min(start+8+fgRad,n);
    bool coarse=false;
#ifdef FG_FINE_PEAK
    // Conservative contrast bound over the filter halo: max-min also
    // catches vertical edges, isolated highlights and dimmer silhouettes.
    float peak=0,low=3.4e38;
    bool fine=false;
    [loop] for(uint y=lo.y;y<hi.y && !fine;y++) {
      [loop] for(uint x=lo.x;x<hi.x;x++) {
        float3 rgb=asfloat(g_photonGrid[k*area+y*n.x+x].xyz);
        float lum=dot(rgb,float3(.2126,.7152,.0722));
        peak=max(peak,lum);
        low=min(low,lum);
        fine=peak>0 && (peak>=FG_FINE_PEAK || peak-low>=FG_FINE_CONTRAST);
        if (fine) break;
      }
    }
    if (peak<=0) continue;
    coarse=!fine && all(start+8<=n);
    if (coarse) InterlockedAdd(g_photonGrid[1].w,1);
#else
    bool active=false;
    [loop] for(uint y=lo.y;y<hi.y && !active;y++) {
      [loop] for(uint x=lo.x;x<hi.x;x++) {
        if (any(g_photonGrid[k*area+y*n.x+x].xyz)) { active=true; break; }
      }
    }
    if (!active) continue;
#endif
    InterlockedOr(g_photonGrid[fgMask(tile,coarse)+k/32].w,1u<<(k&31));
    uint page;
    InterlockedAdd(g_photonGrid[0].w,1,page);
    if (page<FG_PAGES) g_photonGrid[fgMapStart()+tile*FG_LAYERS+k].w=(page+1)|(coarse?0x80000000u:0u);
  }
}
// The directory-to-resolve UAV barrier publishes all page assignments.
// Copy zeros too, so old pages cannot reappear after an occlusion.
#ifdef FG_EXPLORE
uint fgPupilScratch() { return fgMapStart()+4*FG_DIRECTORY; }
uint fgPupilHistory() {
  uint start=UW_OFFSET+UW_GRID_X*UW_GRID_Y*UW_GRID_Z+
    uint(iTweakB.w)*uint(iResolution.x)*uint(iResolution.y)+FG_POOL_CELLS+fgArea();
#ifdef FG_FINE_PEAK
  uint2 n=(fgSize()+1)/2;
  start+=n.x*n.y;
#endif
  return start;
}
#endif
void fgSaveMap(uint base,uint2 pixel) {
#ifdef FG_EXPLORE
  // PSPhoton is finished; publish its freshly cleared visibility bits.
  for(uint m=pixel.y*fgSize().x+pixel.x;m<8*PHOTO_PAIRS;m+=fgArea())
    g_photonGrid[fgPupilHistory()+m]=uint4(g_photonGrid[fgPupilScratch()+m].w,0,0,0);
#endif
  for(uint j=pixel.y*fgSize().x+pixel.x;j<FG_DIRECTORY;
      j+=fgArea()) {
    uint a=fgMapStart()+4*j;
    g_photonGrid[base+j]=uint4(g_photonGrid[a].w,g_photonGrid[a+1].w,
                              g_photonGrid[a+2].w,g_photonGrid[a+3].w);
  }
}
#endif

bool fgProject(SlCamera c,float2 aperture,float3 incoming,int channel,float4 route,
               inout float weight,out float2 pixel) {
  pixel=0;
  float radius=1000*slApertureRadius(c);
  float3 o=float3(aperture,PHOTO_FRONT),d=incoming;
  if (!slWalkLens(o,d,radius,channel,route,-1,weight)) return false;
  float2 ep=o.xy+(PHOTO_EP-o.z)*d.xy/d.z;
  float limit=2*PHOTO_EXIT*radius;
  if (dot(ep,ep)>limit*limit) return false;
  float2 sensor=o.xy+(-slSensorGap(c.focusDistance)-o.z)*d.xy/d.z;
  pixel=.5*iResolution.xy+sensor*float2(-1,1)/(c.sensorHeightMm/iResolution.y);
  return all(pixel>=0) && all(pixel<iResolution.xy);
}

bool fgPreviousRay(SlCamera prev,float2 aperture,float3 ray,Hit hit,float time,
                   out float3 incoming) {
  float3 f,r,u;
  slCameraBasis(prev,f,r,u);
  float3 ro=prev.position+.001*(r*aperture.x+u*aperture.y);
  float3 prevPoint=hit.p;
#ifdef OBJECT_VELOCITY
  if (hit.object>=0 && hit.object<GEN_OBJECT_COUNT)
    prevPoint+=g_objectVelocity[hit.object]*iTime.w;
#endif
  if (hit.object>=0) ray=normalize(prevPoint-ro);
  incoming=-float3(dot(ray,r),dot(ray,u),dot(ray,f));
  if (incoming.z>=0) return false;
  int target=hit.object>=GEN_OBJECT_COUNT ? -1 : hit.object;
  Hit old=traceTarget(ro,ray,time+iTime.w,false,target);
  if (old.object!=hit.object) return false;
  // A translated sphere can hide its own previous surface point.
  return hit.object<0 || distance(old.p,prevPoint)<max(.001,.0001*old.t);
}

void fgRecordPair(uint pairId,int channel,float2 pixel,float value,
                  bool valid,float2 previous) {
  if (!(value>0) || !isfinite(value)) return;
  uint2 sz=fgSize(),cell=uint2(pixel)/FG_PAIR_SCALE;
  uint addr=pairId*fgArea()+cell.y*sz.x+cell.x;
  float2 dims=min(float2(FG_PAIR_SCALE,FG_PAIR_SCALE),iResolution.xy-float2(cell*FG_PAIR_SCALE));
  value/=dims.x*dims.y;
  fgDeposit(addr,channel,value);
  if (!valid) return;
  float2 flow=(previous-pixel)/FG_PAIR_SCALE;
  uint mv=addr+FG_LAYERS*fgArea();
  fgDeposit(mv,0,value*flow.x);
  fgDeposit(mv,1,value*flow.y);
  fgDeposit(mv,2,value*dot(flow,flow));
  fgDeposit(mv,3,value);
}

// Pack adjacent entries into independent 32-bit components of a uint4.
// Radiance is nonnegative. Negative half codes encode log2 for HDR overflow.
uint fgHalf(float x) {
  if (x>65504) return f32tof16(-log2(x));
  return f32tof16(max(0,x));
}
float fgExpand(uint bits) {
  float x=f16tof32(bits & 65535u);
  return x<0 ? exp2(min(127.0,-x)) : x;
}
float4 fgRead(uint base,uint i) {
#ifdef FG_HALF_HISTORY
  uint4 words=g_photonGrid[base+i/2];
  uint2 h=(i&1u) ? words.zw : words.xy;
  return float4(fgExpand(h.x),fgExpand(h.x>>16),fgExpand(h.y),f16tof32(h.y>>16));
#else
  return asfloat(g_photonGrid[base+i]);
#endif
}
void fgWrite(uint base,uint i,float4 v) {
#ifdef FG_HALF_HISTORY
  uint2 h=uint2(fgHalf(v.x)|(fgHalf(v.y)<<16),fgHalf(v.z)|(f32tof16(v.w)<<16));
  if (i&1u) g_photonGrid[base+i/2].zw=h;
  else g_photonGrid[base+i/2].xy=h;
#else
  g_photonGrid[base+i]=asuint(v);
#endif
}
#ifdef FG_PAGES
float4 fgLookup(uint base,uint k,uint2 cell) {
  uint i=fgTile(cell)*FG_LAYERS+k;
  uint page=g_photonGrid[base+i/4][i&3];
#ifdef FG_FINE_PEAK
  // Resolution is read from the previous directory, not the current mask.
  if (page&0x80000000u) cell &= ~1u;
  page &= 0x7fffffffu;
#endif
  // An inactive tile in the dense algorithm contains black with age one.
  if (!page) return float4(0,0,0,1);
  return fgRead(base+FG_DIRECTORY,(page-1)*64+fgLocal(cell));
}
#endif
float4 fgFetch(uint base,uint offset,float2 p) {
  int2 size=int2(fgSize());
  if (!all(isfinite(p)) || any(p<0) || any(p>size-1)) return 0;
  uint2 a=uint2(p), b=min(a+1,uint2(size)-1);
  float2 t=frac(p);
#ifdef FG_PAGES
  float4 x=fgLookup(base,offset,a);
  float4 y=fgLookup(base,offset,uint2(b.x,a.y));
  float4 z=fgLookup(base,offset,uint2(a.x,b.y));
  float4 w=fgLookup(base,offset,b);
#else
  float4 x=fgRead(base,offset+a.y*size.x+a.x);
  float4 y=fgRead(base,offset+a.y*size.x+b.x);
  float4 z=fgRead(base,offset+b.y*size.x+a.x);
  float4 w=fgRead(base,offset+b.y*size.x+b.x);
#endif
  return lerp(lerp(x,y,t.x),lerp(z,w,t.x),t.y);
}

#ifdef FG_FINE_PEAK
float3 fgResolvePairs(uint2 pixel,bool coarse) {
#else
float3 fgResolvePairs(uint2 pixel) {
  const bool coarse=false;
#endif
  const uint2 size=fgSize();
  uint area=fgArea(),bank=area*FG_LAYERS;
  uint history=UW_OFFSET+UW_GRID_X*UW_GRID_Y*UW_GRID_Z+
               uint(iTweakB.w)*uint(iResolution.x)*uint(iResolution.y);
#ifdef FG_PAGES
#ifdef FG_HALF_HISTORY
  uint stride=FG_DIRECTORY+FG_PAGES*32;
#else
  uint stride=FG_DIRECTORY+FG_PAGES*64;
#endif
#elif defined(FG_HALF_HISTORY)
  uint stride=(bank+1)/2;
#else
  uint stride=bank;
#endif
  uint parity=uint(iTime.z)&1u;
  uint2 cell=pixel/FG_PAIR_SCALE;
  // Odd scaling keeps the history cell center on an actual pixel.
  float2 p=(float2(pixel)+.5)/FG_PAIR_SCALE-.5;
  float3 sum=0;
  const int rad=fgRad;
#ifdef FG_PAGES
  uint tile=fgTile(cell);
  if (!coarse) fgSaveMap(history+parity*stride,cell);
  if (coarse) p+=.5;
  [loop] for(uint word=0;word<fgWords;word++) {
    uint mask=g_photonGrid[fgMask(tile,coarse)+word].w;
    [loop] while(mask) {
      uint k=word*32+firstbitlow(mask);
      mask&=mask-1;
      uint offset=k;
#else
  [loop] for(uint k=0;k<FG_LAYERS;k++) {
    uint offset=k*area;
#endif
    float3 value=0;
    float4 moment=0;
    float norm=0;
    int2 center=int2(cell);
    // One box average per 2x2 block conserves current-frame energy.
    // The motion moments use the same four samples as the radiance.
    int first=coarse?0:-rad,last=coarse?1:rad;
    [loop] for(int y=first;y<=last;y++) {
      [loop] for(int x=first;x<=last;x++) {
        int2 q=center+int2(x,y);
        float2 w=max(0,rad+1-abs(float2(q)-p));
        float weight=coarse?1:w.x*w.y;
        q=max(q,-1-q);
        q=clamp(min(q,2*int2(size)-1-q),0,int2(size)-1);
        uint a=k*area+q.y*size.x+q.x;
        value+=weight*asfloat(g_photonGrid[a].xyz);
        moment+=weight*asfloat(g_photonGrid[a+bank]);
        norm+=weight;
      }
    }
    float mass=value.x+value.y+value.z;
    float age=1;
    value/=max(norm,1e-10);
    if (iTime.z>=1 && moment.w>0 && mass>0) {
      float2 flow=moment.xy/moment.w;
      float spread=max(0,moment.z/moment.w-dot(flow,flow));
      float confidence=saturate(moment.w/mass)*rcp(1+spread);
      float2 prev=p+flow;
      float4 old=fgFetch(history+(1-parity)*stride,offset,prev);
      if (old.w>=1 && all(isfinite(old))) {
        float delta=length(value-old.rgb)/max(1e-6,length(value)+length(old.rgb));
        confidence*=1-smoothstep(.65,.98,delta);
        age+=min(old.w,float(FG_HISTORY-1))*confidence*confidence;
        value=lerp(old.rgb,value,rcp(age));
      }
    }
    // No arrivals: write an explicit zero, never retain an occluded ghost.
    uint2 owner=min(cell*FG_PAIR_SCALE+FG_PAIR_SCALE/2,uint2(iResolution.xy)-1);
    if (all(pixel==owner)) {
#ifdef FG_PAGES
      uint page=g_photonGrid[fgMapStart()+tile*FG_LAYERS+k].w & 0x7fffffffu;
      // Exhaustion only drops history writes, never the current contribution.
      if (page) fgWrite(history+parity*stride+FG_DIRECTORY,(page-1)*64+fgLocal(cell),float4(value,age));
#else
      fgWrite(history+parity*stride,k*area+cell.y*size.x+cell.x,float4(value,age));
#endif
    }
    sum+=value;
#ifdef FG_PAGES
    }
#endif
  }
  return sum;
}

#ifdef FG_PAGES
uint fgResolvedBase() {
  return UW_OFFSET+UW_GRID_X*UW_GRID_Y*UW_GRID_Z+
         uint(iTweakB.w)*uint(iResolution.x)*uint(iResolution.y)+FG_POOL_CELLS;
}
#ifdef FG_FINE_PEAK
void fgResolveCoarse(uint2 c) {
  uint2 cell=c*2;
  uint2 owner=min(cell*FG_PAIR_SCALE+FG_PAIR_SCALE/2,uint2(iResolution.xy)-1);
  float3 rgb=fgResolvePairs(owner,true);
  uint addr=fgResolvedBase()+fgArea()+c.y*((fgSize().x+1)/2)+c.x;
  g_photonGrid[addr]=asuint(float4(rgb,1));
}
#endif
void fgResolveGrid(uint2 cell) {
  uint2 owner=min(cell*FG_PAIR_SCALE+FG_PAIR_SCALE/2,uint2(iResolution.xy)-1);
#ifdef FG_FINE_PEAK
  uint addr=fgResolvedBase()+fgArea()+(cell.y/2)*((fgSize().x+1)/2)+cell.x/2;
  float3 rgb=fgResolvePairs(owner,false)+asfloat(g_photonGrid[addr].xyz);
#else
  float3 rgb=fgResolvePairs(owner);
#endif
  g_photonGrid[fgResolvedBase()+cell.y*fgSize().x+cell.x]=asuint(float4(rgb,1));
}
float3 fgUpsample(uint2 pixel) {
  uint2 size=fgSize();
  float2 p=clamp((float2(pixel)+.5)/FG_PAIR_SCALE-.5,0,float2(size-1));
  uint2 a=uint2(p),b=min(a+1,size-1);
  float2 t=frac(p);
  uint base=fgResolvedBase();
  float3 x=asfloat(g_photonGrid[base+a.y*size.x+a.x].xyz);
  float3 y=asfloat(g_photonGrid[base+a.y*size.x+b.x].xyz);
  float3 z=asfloat(g_photonGrid[base+b.y*size.x+a.x].xyz);
  float3 w=asfloat(g_photonGrid[base+b.y*size.x+b.x].xyz);
  return lerp(lerp(x,y,t.x),lerp(z,w,t.x),t.y);
}
#endif
