// GPU path guiding in cosine-projected coordinates. Each (azimuth, r^2)
// bin has equal mass under the unmodified Lambertian proposal. The guide
// changes the proposal only; no historical color enters the rendered image.
static const uint PG_CELLS = 32768u;
#ifdef RGB_GUIDING
static const uint PG_EXTRA = 2u;
#else
static const uint PG_EXTRA = 0u;
#endif
#ifdef REFINE_GUIDE
// Each azimuth quadrant can split its brightest parent into 2x2 children.
// Four uint4 child records and one count record per bank.
static const uint PG_STRIDE = 14u + PG_EXTRA;
static uint pgParents;
uint pgParent(uint packed, uint slot) { return (packed >> (slot*8)) & 255u; }
#else
static const uint PG_STRIDE = 9u + PG_EXTRA;
#endif
#ifdef RESTIR_PT
static bool ptReplay;
#endif
static uint pgCell;
static float pgBlend;
static float pgTotal;

uint pgBase() {
  uint planes = uint(iTweakB.w);
#ifdef RESTIR_CANDIDATES
  planes += 4;
#endif
#if defined(RESTIR_GI) || defined(PT_RECONNECT)
  planes += 8;
#ifdef PT_FILTER
  planes += 4;
#endif
#endif
#ifdef RESTIR_PT
  planes += 6;
#endif
  return UW_OFFSET + UW_GRID_X*UW_GRID_Y*UW_GRID_Z +
         planes*uint(iResolution.x)*uint(iResolution.y);
}

// PSPhoton owns the update. The training bank receives atomic writes only
// during PSMain. A frozen proposal is used by both NEE and continuation.
void pgUpdate(uint2 pixel) {
  uint index = pixel.x+pixel.y*uint(iResolution.x);
  uint pixels = uint(iResolution.x)*uint(iResolution.y);
  [loop] for (uint cell=index; cell<PG_CELLS; cell+=pixels) {
    uint dst = pgBase()+cell*PG_STRIDE;
    uint src = dst+PG_CELLS*PG_STRIDE;
    if (iTweakB.z < 0) {
      [unroll] for (uint j=0; j<PG_STRIDE; ++j) {
        g_photonGrid[src+j] = 0;
        g_photonGrid[dst+j] = 0;
      }
      continue;
    }
#ifdef RESTIR_PT
    // Freeze the source proposal before folding in its own paths.
    [unroll] for (uint j=0; j<PG_STRIDE; ++j)
      g_photonGrid[src+PG_CELLS*PG_STRIDE+j] = g_photonGrid[dst+j];
#endif
    uint samples = min(g_photonGrid[src].x,32768u);
    float oldCount = asfloat(g_photonGrid[dst].x);
#ifdef REFINE_GUIDE
    // Stable parent estimates keep a single bright sample from moving a
    // split to a different direction before the children can learn.
    float decay = .93*min(1.0,2048.0/max(oldCount,1.0));
#else
    float decay = .85*min(1.0,512.0/max(oldCount,1.0));
#endif
    float total = 0;
#ifdef REFINE_GUIDE
    uint parents = 0, winner = 0;
    float peak = 0;
    float4 peaks = 0;
#endif
    [unroll] for (uint k=1; k<=8; ++k) {
      float4 fresh = float4(g_photonGrid[src+k]);
#ifdef REFINE_GUIDE
      // Share a small prior between adjacent equal-area radial bins.
      // Reflect at the radial boundaries so the total mass is unchanged.
      float smooth = .18*saturate(1-(samples+oldCount*decay)/1024);
      fresh += smooth*(fresh.xxyz + fresh.yzww - 2*fresh);
#endif
      float4 mass = asfloat(g_photonGrid[dst+k])*decay + fresh;
      total += dot(mass,float4(1,1,1,1));
#ifdef REFINE_GUIDE
      [unroll] for (uint b=0; b<4; ++b) {
        if (mass[b]>peak) { peak=mass[b]; winner=4*(k-1)+b+1; }
      }
      if ((k&1u)==0) {
        uint slot = k/2-1;
        peaks[slot] = peak;
        parents |= winner<<(slot*8);
        peak=0; winner=0;
      }
#endif
      g_photonGrid[dst+k] = asuint(mass);
      g_photonGrid[src+k] = 0;
    }
    float count = samples + oldCount*decay;
#ifdef REFINE_GUIDE
    uint previous = g_photonGrid[dst].z;
    float4 hits = asfloat(g_photonGrid[dst+13])*decay + float4(g_photonGrid[src+13]);
    [unroll] for (uint i=0; i<4; ++i) {
      uint shift = 8*i;
      if (count<32 || peaks[i]<total*.04) parents &= ~(255u<<shift);
      uint parent = pgParent(parents,i);
      bool same = parent!=0 && parent==pgParent(previous,i);
      float4 sub = asfloat(g_photonGrid[dst+9+i])*decay + float4(g_photonGrid[src+9+i]);
      if (!same) { sub=0; hits[i]=0; }
      g_photonGrid[dst+9+i] = asuint(sub);
      g_photonGrid[src+9+i] = 0;
    }
    g_photonGrid[dst+13] = asuint(hits);
    g_photonGrid[src+13] = 0;
    g_photonGrid[dst] = uint4(asuint(count),asuint(total),parents,0);
#else
    g_photonGrid[dst] = asuint(float4(count,total,0,0));
#endif
#ifdef RGB_GUIDING
    // Two records per cell. Store the proposal weights in the spare w lanes.
    uint a = dst+PG_STRIDE-2, b = src+PG_STRIDE-2;
    float3 m = decay*asfloat(g_photonGrid[a].xyz)+float3(g_photonGrid[b].xyz)/8192;
    float3 q = decay*asfloat(g_photonGrid[a+1].xyz)+float3(g_photonGrid[b+1].xyz)/2048;
    float inv = rcp(max(1,count));
    float3 sd = sqrt(max(0,q*inv-m*m*inv*inv));
    float3 w = (sd+.02)/(sd.x+sd.y+sd.z+.06);
    g_photonGrid[a] = asuint(float4(m,w.x));
    g_photonGrid[a+1] = asuint(float4(q,w.y));
    g_photonGrid[b] = 0;
    g_photonGrid[b+1] = 0;
#endif
    g_photonGrid[src] = 0;
  }
}

// Separate the primary and secondary tables. Hash collisions mix proposals,
// never visibility, radiance or path weights.
void pgBegin(Hit h, Mat m, int bounce) {
#ifdef REFINE_GUIDE
  pgParents = 0;
#endif
  pgCell = 0;
  pgBlend = 0;
  pgTotal = 0;
  if (bounce>1 || m.rough<.32 || m.metal>.5 || m.leaf>0 || m.coat>0) return;
  int3 voxel = int3(floor(h.p/GUIDE_CELL_SIZE));
  uint3 n = uint3(round((h.n+1)*1.5));
  uint key = hash(asuint(voxel.x)*73856093u ^ asuint(voxel.y)*19349663u ^
                  asuint(voxel.z)*83492791u ^ (n.x+4*n.y+16*n.z)*0x9e3779b9u);
  uint cell = (key & (PG_CELLS/2-1)) + uint(bounce)*(PG_CELLS/2);
  pgCell = pgBase()+cell*PG_STRIDE;
#ifdef RESTIR_PT
  if (ptReplay) pgCell += 2*PG_CELLS*PG_STRIDE;
#endif
  float2 stats = asfloat(g_photonGrid[pgCell].xy);
  pgTotal = stats.y;
#ifdef REFINE_GUIDE
  pgParents = g_photonGrid[pgCell].z;
#endif
  if (pgTotal>0) pgBlend = GUIDE_STRENGTH*saturate((stats.x-16)/(stats.x+64));
}

uint2 pgFineBin(float3 n, float3 wi) {
  float3 t = normalize(abs(n.z)<.999 ? cross(n,float3(0,0,1)) : cross(n,float3(1,0,0)));
  float2 v = float2(dot(wi,t),dot(wi,cross(n,t)));
  float u = dot(v,v)>0 ? frac(atan2(v.y,v.x)/(2*PI_F)+1) : 0;
  return min(uint2(u*16,8*saturate(dot(v,v))),uint2(15,7));
}

float4 pgWeights(uint azimuth) {
  float4 mass = asfloat(g_photonGrid[pgCell+1+azimuth]);
  return (1-pgBlend)+mass*(32*pgBlend/pgTotal);
}

#ifdef REFINE_GUIDE
// The four ratios sum to four: refining a bin never changes its mass.
// Keep the uniform exploration term separate from the learned mass.
float4 pgChildren(uint lane, float parentRatio) {
  uint slot = lane/8;
  if (pgParent(pgParents,slot)!=lane+1) return 1;
  float hits = asfloat(g_photonGrid[pgCell+13][slot]);
  float4 mass = asfloat(g_photonGrid[pgCell+9+slot]);
  float total = dot(mass,float4(1,1,1,1));
  if (hits<24 || total<=0) return 1;
  float learned = saturate(1-(1-pgBlend)/parentRatio);
  // Shrink nearly uniform or sparsely observed splits toward their parent.
  float4 p = mass/total;
  float contrast = saturate((dot(p,p)-.25)*6);
  float confidence = contrast*(hits-24)/(hits+64);
  return lerp(1.0.xxxx,mass*(4/total),confidence*learned);
}

float2 pgSubWarp(float2 u, float4 w) {
  if (all(w==1)) return u;
  float y = 4*u.y;
  bool upper = y>=w.x+w.y;
  if (upper) y -= w.x+w.y;
  float2 row = upper ? w.zw : w.xy;
  float x = u.x*(row.x+row.y);
  bool right = x>=row.x;
  return .5*float2(right ? 1+(x-row.x)/row.y : x/row.x,
                   float(upper)+y/(row.x+row.y));
}
#endif

float pgPdfRatio(float3 n, float3 wi) {
  if (pgBlend<=0) return 1;
  uint2 fine = pgFineBin(n,wi);
  uint2 bin = fine>>1;
  float ratio = pgWeights(bin.x)[bin.y];
#ifdef REFINE_GUIDE
  ratio *= pgChildren(4*bin.x+bin.y,ratio)[2*(fine.x&1)+(fine.y&1)];
#endif
  return ratio;
}

// Invert the marginal azimuth CDF and the conditional radial CDF. Remap
// both residuals so the existing stratified camera sequence remains usable.
float2 pgWarp(float2 u) {
  if (pgBlend<=0) return u;
  float y = 32*u.y;
  [loop] for (uint a=0; a<8; ++a) {
    float4 w = pgWeights(a);
    float row = dot(w,float4(1,1,1,1));
    if (y<row || a==7) {
      float x = u.x*row;
      [unroll] for (uint b=0; b<4; ++b) {
        if (x<w[b] || b==3) {
          float2 local = saturate(float2(x/w[b],y/row));
#ifdef REFINE_GUIDE
          local = pgSubWarp(local,pgChildren(4*a+b,w[b]));
#endif
          return min((float2(b,a)+local)*float2(.25,.125),.99999994);
        }
        x -= w[b];
      }
    }
    y -= row;
  }
  return u;
}

struct PgSample {
  uint addr, lane;
#ifdef REFINE_GUIDE
  uint child;
#endif
  float3 prefix, scale;
};

PgSample pgRecord(float3 n, float3 wi, float3 throughput, float3 f, float3 prefix) {
  PgSample s = (PgSample)0;
#ifdef RESTIR_PT
  if (ptReplay) return s;
#endif
  if (pgCell==0) return s;
  uint2 fine = pgFineBin(n,wi);
  uint2 bin = fine>>1;
  s.addr = pgCell + PG_CELLS*PG_STRIDE;
  s.lane = 4*bin.x+bin.y;
#ifdef REFINE_GUIDE
  if (pgParent(pgParents,s.lane/8)==s.lane+1)
    s.child = 1+2*(fine.x&1)+(fine.y&1);
#endif
  s.prefix = prefix;
  // Returned RGB includes throughput * f * cos / p_mix. Remove the
  // upstream response but retain cos/(pi*p_mix) for unbiased bin mass.
  s.scale = 1/(PI_F*max(throughput*f,1e-7));
#ifndef RGB_GUIDING
  s.scale *= float3(.2126,.7152,.0722);
#endif
  return s;
}

void pgAdd(uint addr, uint lane, uint q) {
  switch (lane) {
    case 0: InterlockedAdd(g_photonGrid[addr].x,q); break;
    case 1: InterlockedAdd(g_photonGrid[addr].y,q); break;
    case 2: InterlockedAdd(g_photonGrid[addr].z,q); break;
    default: InterlockedAdd(g_photonGrid[addr].w,q); break;
  }
}

void pgLearn(PgSample s, float3 result) {
  if (s.addr==0) return;
  uint previous;
  InterlockedAdd(g_photonGrid[s.addr].x,1u,previous);
  if (previous>=32768u) return;
#ifdef REFINE_GUIDE
  if (s.child>0) pgAdd(s.addr+13,s.lane/8,1u);
#endif
#ifdef RGB_GUIDING
  float3 rgb = max(result-s.prefix,0)*s.scale;
  if (!all(isfinite(rgb))) return;
  float3 x = log(1+min(rgb,64));
  uint b = s.addr+PG_STRIDE-2, a = b-PG_CELLS*PG_STRIDE;
  [unroll] for (uint c=0;c<3;++c) {
    pgAdd(b,c,uint(round(x[c]*8192)));
    pgAdd(b+1,c,uint(round(x[c]*x[c]*2048)));
  }
  float2 rg = asfloat(uint2(g_photonGrid[a].w,g_photonGrid[a+1].w));
  float3 weights = any(rg>0) ? float3(rg,1-rg.x-rg.y) : (1.0/3).xxx;
  float energy = sqrt(dot(rgb*rgb,.5*weights+1.0/6));
#else
  float energy = dot(max(result-s.prefix,0),s.scale);
#endif
  // Q10, at most 32768 * 65536 fits in uint32. Clip training only.
  if (!(energy>0) || !isfinite(energy)) return;
  uint q = uint(round(min(energy,64.0)*1024));
  uint addr = s.addr+1+s.lane/4;
  pgAdd(addr,s.lane&3u,q);
#ifdef REFINE_GUIDE
  if (s.child>0) pgAdd(s.addr+9+s.lane/8,s.child-1,q);
#endif
}
