// First diffuse receiver x, first non-emissive scattering vertex y.
// Li(y -> x) is treated as direction-independent only on rough dielectrics.
struct GiPath {
  float3 x, nx, base;
  int material;
#ifdef PT_RECONNECT
  Mat receiver;
  float3 wo, cameraWeight;
#endif
  float3 y, ny, ratio, tail;
  float transfer;
  bool active, connected;
};

struct GiReservoir {
  float3 x, nx, base;
  int material;
#ifdef PT_RECONNECT
  Mat receiver;
  float3 wo, cameraWeight;
#endif
  float3 y, ny, incoming, source;
  float mass, count;
  float3 sum;
};

bool giDiffuse(Mat m) {
  return m.rough >= .4 && m.metal < .05 && m.leaf == 0 && m.coat == 0 &&
         m.transmission <= .01 && m.emissionStrength == 0;
}

uint giAddress(uint2 pixel, uint bank) {
  uint2 size = uint2(iResolution.xy);
  uint offset = uint(iTweakB.w);
#ifdef RESTIR_CANDIDATES
  offset += 4;
#endif
  return UW_OFFSET + UW_GRID_X*UW_GRID_Y*UW_GRID_Z +
         (offset+bank*4)*size.x*size.y + 4*(pixel.x+pixel.y*size.x);
}

uint giPack(float3 n) {
  float2 v = n.xy / max(dot(abs(n),float3(1,1,1)),1e-8);
  if (n.z < 0) v = (1-abs(v.yx))*float2(v.x>=0?1:-1,v.y>=0?1:-1);
  uint2 bits = uint2(round(saturate(v*.5+.5)*65535));
  return bits.x | (bits.y<<16);
}

float3 giUnpack(uint bits) {
  float2 xy = float2(bits&65535u,bits>>16)*(2.0/65535.0)-1;
  float3 n = float3(xy,1-abs(xy.x)-abs(xy.y));
  if (n.z<0) n.xy = (1-abs(xy.yx))*float2(xy.x>=0?1:-1,xy.y>=0?1:-1);
  return normalize(n);
}

// Keep the exact sum for display. Only the reservoir winner is persisted.
// incoming is the sample divided by receiver response and luminance.
void giOffer(inout GiReservoir r, float3 source, float3 y, float3 ny, float3 response,
             float3 weightedRGB, float count, inout uint rng) {
  r.count += count;
#ifdef PT_RECONNECT
  float mass = length(weightedRGB);
#else
  float mass = dot(weightedRGB,float3(.2126,.7152,.0722));
#endif
  if (!(mass > 1e-10) || !isfinite(mass)) return;
  r.sum += weightedRGB;
  r.mass += mass;
  if (uniform01(rng)*r.mass < mass) {
    // The winning camera sample can be offset from the pixel anchor.
    // Its actual ray origin is required by the next frame's Jacobian.
    r.source = source;
    r.y = y;
    r.ny = ny;
    r.incoming = weightedRGB / mass / max(response,1e-8);
  }
}

void giCollect(inout GiReservoir r, GiPath path, float3 aerial, inout uint rng) {
  if (!path.active) return;
  if (r.count == 0) {
    r.x = path.x;
    r.nx = path.nx;
    r.material = path.material;
    r.base = path.base*aerial;
#ifdef PT_RECONNECT
    r.receiver = path.receiver;
    r.wo = path.wo;
    r.cameraWeight = path.cameraWeight*aerial;
#endif
  }
  if (r.material != path.material || dot(path.nx,r.nx)<.97 ||
      abs(dot(path.x-r.x,r.nx))>.01 || length(path.x-r.x)>.12) return;
  // Include misses and ineligible second vertices as zero samples of the
  // reusable integral. Their original path contributions stay in the image.
  giOffer(r,path.x,path.y,path.ny,path.base*aerial*path.transfer,
          path.tail*aerial,1,rng);
}

void giStore(uint addr, GiReservoir r) {
  g_photonGrid[addr] = uint4(asuint(r.mass>0 ? r.source : r.x),asuint(r.material));
  g_photonGrid[addr+1] = asuint(float4(r.nx,r.count));
  g_photonGrid[addr+2] = uint4(asuint(r.y),giPack(r.ny));
  g_photonGrid[addr+3] = asuint(float4(r.incoming,r.mass/max(r.count,1)));
}

void giReconnect(inout GiReservoir r, int2 pixel, uint bank, float cap,
                 float radius, float time, inout uint rng) {
  if (any(pixel<0) || any(pixel>=int2(iResolution.xy))) return;
  uint addr = giAddress(pixel,bank);
  uint4 pos = g_photonGrid[addr];
  float4 surf = asfloat(g_photonGrid[addr+1]);
  if (surf.w<=0 || asint(pos.w)!=r.material || dot(surf.xyz,r.nx)<.96) return;
  float3 source = asfloat(pos.xyz);
  if (length(source-r.x)>radius || abs(dot(source-r.x,r.nx))>.01) return;
  float count = min(cap,surf.w);
#ifdef PT_CONFIDENCE
  // Reduce both mass and normalization, including for zero-valued paths.
  float3 separation = source-r.x;
  float planeError = abs(dot(separation,r.nx))/.01;
  float normalError = max(0,1-dot(surf.xyz,r.nx));
  count *= rcp(1 + 12*normalError + planeError*planeError +
               .5*dot(separation,separation)/(radius*radius));
#endif
  float4 light = asfloat(g_photonGrid[addr+3]);
  if (light.w<=0) { r.count += count; return; }
  uint4 endData = g_photonGrid[addr+2];
  float3 y = asfloat(endData.xyz), ny = giUnpack(endData.w);
  float3 oldV = y-source, newV = y-r.x;
  float d0 = length(oldV), d = length(newV);
  if (min(d0,d)<.02) return;
  float3 wi = newV/d;
  float oldCos = dot(ny,-oldV/d0), newCos = dot(ny,-wi);
  if (min(oldCos,newCos)<.05 || dot(wi,oldV/d0)<.97) return;
  // dOmega_new / dOmega_old at the same secondary surface element.
  float J = (newCos/oldCos)*(d0*d0)/(d*d);
  if (J<.5 || J>2) return;
#ifdef PT_CONFIDENCE
  // Symmetric area distortion and angular change at the cached vertex.
  float distortion = max(J,rcp(J))-1;
  count *= rcp(1 + distortion*distortion + 12*max(0,1-dot(wi,oldV/d0)));
#endif
  float cosine = dot(r.nx,wi);
  if (cosine<=0) { r.count += count; return; }
  Hit blocker = traceBounded(r.x,wi,time,true,-1,d-MESH_RAY_EPS*2,0);
  if (blocker.object>=0) { r.count += count; return; }
#ifdef PT_RECONNECT
  // Keep the complete suffix including all later bounces. The stored
  // incoming factor already contains the inverse source proposal PDF.
  float3 f = evalBSDFFull(r.nx,r.receiver,r.wo,wi);
  float3 response = r.cameraWeight*f*(cosine*fogTransmittance(r.x,wi,d));
  r.sum += response*light.rgb*(light.w*J*count);
  r.count += count;
#else
  float3 response = r.base*(cosine*fogTransmittance(r.x,wi,d));
  giOffer(r,r.x,y,ny,response,response*light.rgb*(light.w*J*count),count,rng);
#endif
}

#ifdef PT_FILTER
// Two records per pixel per bank after both GI banks. Never feed spatial
// filtering or shifted paths back into history.
uint ptHistory(uint2 pixel, uint bank) {
  uint2 size=uint2(iResolution.xy);
  return giAddress(uint2(0,0),0)+(8+2*bank)*size.x*size.y+2*(pixel.x+pixel.y*size.x);
}

uint ptColorKey(float3 albedo) {
  uint3 c=uint3(round(saturate(albedo)*255));
  return c.x|(c.y<<8)|(c.z<<16);
}

void ptSave(uint addr, GiReservoir r, float3 fresh, float M, float4 older) {
  g_photonGrid[addr]=uint4(asuint(fresh/max(M,1)),ptColorKey(r.receiver.albedo));
  g_photonGrid[addr+1]=asuint(older);
}

void ptFilterHistory(inout GiReservoir r, int2 center, uint bank, uint used,
                     float radius, uint dest, float3 fresh, float M) {
  float4 carry=0;
  [loop] for (int i=0;i<25;++i) {
    int2 delta=int2(i%5,i/5)-2;
    bool central=i==12;
    int dist2=delta.x*delta.x+delta.y*delta.y;
    if (dist2>5) continue;
    int2 p=center+delta;
    if (any(p<0) || any(p>=int2(iResolution.xy))) continue;
    uint bit=uint(clamp(4+delta.x+3*delta.y,0,8));
    bool overlap=dist2<=1 && (used & (1u<<bit))!=0;
    if (overlap && !central) continue;
    uint src=giAddress(p,bank);
    uint4 pos=g_photonGrid[src];
    float4 surf=asfloat(g_photonGrid[src+1]);
    if (surf.w<=0 || asint(pos.w)!=r.material) continue;
    float3 offset=asfloat(pos.xyz)-r.x;
    float nd=dot(surf.xyz,r.nx);
    if (nd<.97 || abs(dot(offset,r.nx))>.006 || length(offset)>radius) continue;
    uint h=ptHistory(p,bank);
    uint4 sampleData=g_photonGrid[h];
    float3 albedo=float3(sampleData.w&255,(sampleData.w>>8)&255,(sampleData.w>>16)&255)/255;
    float3 diff=albedo-saturate(r.receiver.albedo);
    float w=saturate((nd-.97)/.03)*saturate(1-16*dot(diff,diff))*
            saturate(1-dot(offset,offset)/(radius*radius));
    float3 value=asfloat(sampleData.xyz);
    if (central) {
      // The reconnected representative shares this pixel's fresh paths.
      // Only the older part of the temporal chain is disjoint in that case.
      float4 old=asfloat(g_photonGrid[h+1]);
      float n=min(4*M,old.w)*w*.85;
      r.sum+=old.rgb*n;
      r.count+=n;
      float total=n+surf.w;
      carry=float4((old.rgb*n+value*surf.w)/total,min(5*M,total)*w);
    }
    if (!overlap) {
      float n=min(M,surf.w)*w*rcp(1+.28*dist2);
      r.sum+=value*n;
      r.count+=n;
    }
  }
  ptSave(dest,r,fresh,M,carry);
}
#endif

float3 giResolve(GiReservoir r, uint2 pixel, SlCamera cam, SlCamera prev, inout uint rng) {
  uint frame = uint(iTime.z), bank = frame&1;
  uint addr = giAddress(pixel,bank);
#ifdef PT_FILTER
  uint dest=ptHistory(pixel,bank);
  uint used=0;
#endif
  float2 q;
  if (frame==0 || r.count==0 || !slWorldToPixel(prev,r.x,iResolution.xy,q) ||
      any(q<0) || any(q>=iResolution.xy)) {
    giStore(addr,r);
#ifdef PT_FILTER
    ptSave(dest,r,r.sum,r.count,0);
#endif
    return 0;
  }
  float3 fresh = r.sum;
  float M = r.count;
  float pitch = cam.sensorHeightMm / (max(cam.focalLengthMm,.001)*iResolution.y);
  float radius = clamp(7*pitch*length(cam.position-r.x),.025,.32);
  int2 center = int2(floor(q));
#ifdef PT_RECONNECT
  // Only fresh paths enter history. Combine independent source reservoirs
  // without recursively propagating old visibility or BSDF approximations.
  giStore(addr,r);
  giReconnect(r,center,bank^1,M,radius,frameTime(),rng);
#ifdef PT_FILTER
  if (r.count>M) used=1u<<4;
#endif
  uint rotation = hash(rng)&3;
  [loop] for (uint i=0;i<PT_NEIGHBORS;++i) {
    uint k=(rotation+i)&3;
    int d=k<2 ? 1 : -1;
    int2 delta=(k&1) ? int2(d,0) : int2(0,d);
    float before=r.count;
    giReconnect(r,center+delta,bank^1,M,radius,frameTime(),rng);
#ifdef PT_FILTER
    if (r.count>before) used |= 1u<<(4+delta.x+3*delta.y);
#endif
  }
#ifdef PT_FILTER
  ptFilterHistory(r,center,bank^1,used,radius,dest,fresh,M);
#endif
#else
  giReconnect(r,center,bank^1,3*M,radius,frameTime(),rng);
  // Only the temporal chain feeds back. Spatial neighbors affect display once.
  giStore(addr,r);
#if GI_NEIGHBORS > 0
  float angle = uniform01(rng)*2*PI_F;
  [loop] for (int i=0;i<GI_NEIGHBORS;++i) {
    float phi = angle + i*(2*PI_F/GI_NEIGHBORS);
    int2 delta = int2(round(float2(cos(phi),sin(phi))*(2+2*uniform01(rng))));
    giReconnect(r,center+delta,bank^1,M,radius,frameTime(),rng);
  }
#endif
#endif
  return r.sum*(M/r.count)-fresh;
}
