float3 atlasToWorld(float3 tn, float3 base, float3 tangent) {
  float3 T = tangent-base*dot(base,tangent);
  if (dot(T,T)<1e-8) T = cross(base,abs(base.y)<0.99 ? float3(0,1,0) : float3(1,0,0));
  T = normalize(T);
  return normalize(T*tn.x+cross(base,T)*tn.y+base*max(tn.z,0.05));
}

// Wrap within the normal layer, including the bilinear neighbors at seams.
float3 atlasNormal(float2 uv, float3 base, float3 tangent) {
  uint w, height;
  SandAtlas.GetDimensions(w,height);
  if (height < 3) return base;
  float layer = float(height/3);
  float2 tile = frac(uv);
  float row = tile.y*layer-0.5;
  // Hardware wraps U. V wraps across the entire atlas, so blend the two
  // edge rows explicitly only inside the half-texel seam.
  float3 tex;
  if (row < 0 || row > layer-1) {
    float3 last = SandAtlas.SampleLevel(SandSamp,float2(tile.x,(2*layer-0.5)/height),0).xyz;
    float3 first = SandAtlas.SampleLevel(SandSamp,float2(tile.x,(layer+0.5)/height),0).xyz;
    tex = lerp(last,first,frac(row));
  } else {
    tex = SandAtlas.SampleLevel(SandSamp,float2(tile.x,(tile.y+1)/ATLAS_LAYERS),0).xyz;
  }
  float3 tn = tex*2-1;
  return atlasToWorld(tn,base,tangent);
}

// Signed first-order footprint: displacement and direction change for
// one screen pixel on each axis. Opposite signs allow a focus crossing.
struct RayFootprint {
  float2 circular;
#ifdef SURFACE_FOOTPRINT
  float3 px, py, dx, dy;
#endif
};

#ifdef SURFACE_FOOTPRINT
float3 tangentPart(float3 a, float3 n) { return a - n*dot(a,n); }

void triangleBasis(GenTriangle t, out float3 normal, out float3 gu, out float3 gv) {
  float3 a = t.p1-t.p0, b = t.p2-t.p0;
  normal = cross(a,b);
  float3 dual = normal / max(dot(normal,normal),1e-30);
  gu = cross(b,dual);
  gv = cross(dual,a);
  normal = normalize(normal);
}

float3 surfaceStep(float3 p, float3 d, float t, float3 ray, float3 n) {
  float3 delta = p+t*d;
  float c = dot(n,ray);
  return delta - ray*(dot(n,delta) / (c < 0 ? min(c,-1e-4) : max(c,1e-4)));
}

float3 changeDirection(float3 d, float3 dn, float3 ray, float3 n, float eta) {
  float c = -dot(n,ray);
  float dc = -dot(n,d)-dot(dn,ray);
  if (eta == 0) return d+2*(dc*n+c*dn); // reflection including TIR
  float ct = sqrt(saturate(1-eta*eta*(1-c*c)));
  float slope = eta*eta*c/max(ct,1e-3);
  return eta*d+(eta-slope)*dc*n+(eta*c-ct)*dn;
}

#if defined(FOOTPRINT_OCEAN) || defined(SPECULAR_OCEAN_AA)
float3 waterGeom(float3 p, float time, GenObject o) {
#ifdef DISPLACED_SWELLS
  // Only the two long waves displace the intersection.
  float2 g = oceanWaveGrad(p.xz,float2(0.82,0.57),11*o.size.z,0.22*o.radius,0,time,1)
           + oceanWaveGrad(p.xz,float2(0.45,0.89),6.5*o.size.z,0.18*o.radius,1.7,time,1);
  return normalize(float3(-g.x,1,-g.y));
#else
  return float3(0,1,0);
#endif
}

float3 waterStep(float3 p, float3 delta, float time, GenObject o, float4 dp) {
  float unused;
  float3 unusedCov;
  // Evaluate at fixed shutter time, including phase warp and distance fades.
  return oceanNormalFiltered(p+0.5*delta,time,o.size.z,o.radius,o.size.x,dp,unused,unusedCov)
       - oceanNormalFiltered(p-0.5*delta,time,o.size.z,o.radius,o.size.x,dp,unused,unusedCov);
}
#endif

#if defined(FOOTPRINT_NORMAL_MAP) || defined(SPECULAR_NORMAL_AA)
float2 analyticUVStep(Hit h, float3 dp, float3 dn, int kind) {
  if (kind == 0) {
    float l = max(length(h.n.xz),1e-4);
    return float2((h.n.x*dn.z-h.n.z*dn.x)/(2*PI_F*l*l),-dn.y/(PI_F*l));
  }
  return abs(h.n.y)>0.5 ? dp.xz : (abs(h.n.x)>0.5 ? dp.zy : dp.xy);
}
#endif

void ellipseAxes(float2 x, float2 y, out float major, out float minor, out float2 axis) {
  // Principal axes of J J^T. Use det(J) for a stable minor axis.
  if (!all(isfinite(float4(x,y)))) { major=minor=0; axis=0; return; }
  x = clamp(x,-1e7,1e7);
  y = clamp(y,-1e7,1e7);
  float2 diag = x*x+y*y;
  float b = x.x*x.y+y.x*y.y;
  float diff = diag.x-diag.y;
  float lambda = 0.5*(diag.x+diag.y+length(float2(diff,2*b)));
  major = sqrt(lambda);
  minor = abs(x.x*y.y-x.y*y.x)/max(major,1e-6);
  axis = diff >= 0 ? float2(lambda-diag.y,b) : float2(b,lambda-diag.x);
  axis /= max(length(axis),1e-10);
}

#include "specular_aa.hlsli"

#ifdef FOOTPRINT_NORMAL_MAP
// Differentiate the same filtered normal used by the center ray. The
// filtering kernel is held fixed over this one-pixel difference.
float3 mappedStep(Hit h, float3 dn, float2 duv, float scale, NormalKernel k) {
  float2 plus = (h.uv+0.5*duv)*scale, minus = (h.uv-0.5*duv)*scale;
  float3 np = normalize(h.n+0.5*dn), nm = normalize(h.n-0.5*dn);
#ifdef SPECULAR_NORMAL_AA
  float unused;
  return filteredNormal(k,plus,np,h.tangent,unused)-filteredNormal(k,minus,nm,h.tangent,unused);
#else
  return atlasNormal(plus,np,h.tangent)-atlasNormal(minus,nm,h.tangent);
#endif
}
#endif

void transportFootprint(inout RayFootprint f, Hit h, float3 ray, float3 n, float eta,
                        float time, float normalScale, NormalKernel kernel) {
  float3 geom = h.n, nx = 0, ny = 0;
  float3 gu = 0, gv = 0, nu = 0, nv = 0;
  if (h.object >= GEN_OBJECT_COUNT) {
    GenTriangle t = triangleAtTime(h.object-GEN_OBJECT_COUNT,time);
    triangleBasis(t,geom,gu,gv);
    nu = t.n1-t.n0;
    nv = t.n2-t.n0;
    float inv = rcp(max(length(t.n0+h.bary.x*nu+h.bary.y*nv),1e-4));
    nu = tangentPart(nu,h.n)*inv;
    nv = tangentPart(nv,h.n)*inv;
  }
#ifdef FOOTPRINT_OCEAN
  if (h.object < GEN_OBJECT_COUNT) {
    GenObject water = g_objects[h.object];
    if (water.type == 3) geom = waterGeom(h.p,time,water);
  }
#endif
  f.px = surfaceStep(f.px,f.dx,h.t,ray,geom);
  f.py = surfaceStep(f.py,f.dy,h.t,ray,geom);
  if (h.object >= GEN_OBJECT_COUNT) {
    nx = dot(f.px,gu)*nu + dot(f.px,gv)*nv;
    ny = dot(f.py,gu)*nu + dot(f.py,gv)*nv;
#ifdef FOOTPRINT_NORMAL_MAP
    if (normalScale > 0) {
      GenTriangle t = loadGenTriangle(h.object-GEN_OBJECT_COUNT);
      float2 u = t.uv1-t.uv0, v = t.uv2-t.uv0;
      nx = mappedStep(h,nx,dot(f.px,gu)*u+dot(f.px,gv)*v,normalScale,kernel);
      ny = mappedStep(h,ny,dot(f.py,gu)*u+dot(f.py,gv)*v,normalScale,kernel);
    }
#endif
  } else {
    GenObject o = g_objects[h.object];
    if (o.type == 0) {
      nx = f.px/max(o.radius,1e-6);
      ny = f.py/max(o.radius,1e-6);
    }
#ifdef FOOTPRINT_OCEAN
    if (o.type == 3) {
      float4 dp = 0;
#ifdef SPECULAR_OCEAN_AA
      // Dielectric transport samples the unfiltered wave phase.
      if (g_materials[h.material].transmission<=0.01) dp = float4(f.px.xz,f.py.xz);
#endif
      nx = waterStep(h.p,f.px,time,o,dp);
      ny = waterStep(h.p,f.py,time,o,dp);
    }
#endif
#ifdef FOOTPRINT_NORMAL_MAP
    if (normalScale > 0) {
      nx = mappedStep(h,nx,analyticUVStep(h,f.px,nx,o.type),normalScale,kernel);
      ny = mappedStep(h,ny,analyticUVStep(h,f.py,ny,o.type),normalScale,kernel);
    }
#endif
  }
  float side = dot(h.n,n)<0 ? -1 : 1;
  f.dx = changeDirection(f.dx,side*tangentPart(nx,n),ray,n,eta);
  f.dy = changeDirection(f.dy,side*tangentPart(ny,n),ray,n,eta);
}

#ifdef EMISSION_ELLIPSE
float3 ellipseEmission(Hit h, float3 ray, RayFootprint f) {
  int3 desc = g_emissionMaps[h.material];
  if (desc.y == 0) return emitted(h.material,h.uv);
  float3 n = h.n, u, v;
  if (h.object >= GEN_OBJECT_COUNT) {
    GenTriangle t = loadGenTriangle(h.object-GEN_OBJECT_COUNT);
    float3 gu, gv;
    triangleBasis(t,n,gu,gv);
    u = gu*(t.uv1.x-t.uv0.x)+gv*(t.uv2.x-t.uv0.x);
    v = gu*(t.uv1.y-t.uv0.y)+gv*(t.uv2.y-t.uv0.y);
  } else {
    GenObject o = g_objects[h.object];
    if (o.type == 0) {
      float r = max(o.radius,1e-6), l = max(length(n.xz),1e-4);
      u = float3(-n.z,0,n.x)/(2*PI_F*r*l*l);
      v = -tangentPart(float3(0,1,0),n)/(PI_F*r*l);
    } else {
      u = abs(n.y)<=0.5 && abs(n.x)>0.5 ? float3(0,0,1) : float3(1,0,0);
      v = abs(n.y)>0.5 ? float3(0,0,1) : float3(0,1,0);
    }
  }
  float3 px = surfaceStep(f.px,f.dx,h.t,ray,n);
  float3 py = surfaceStep(f.py,f.dy,h.t,ray,n);
  float2 x = float2(dot(px,u),dot(px,v))*desc.yz;
  float2 y = float2(dot(py,u),dot(py,v))*desc.yz;
  float major,minor;
  float2 axis;
  ellipseAxes(x,y,major,minor,axis);
  float width = max(1.0,max(minor,major/8));
  // Suppress phase beating near Nyquist when just a few base-level
  // samples span several texels. Keep the added prefilter below one mip.
  width = max(width,min(2.0,major*0.8));
  int taps = clamp(int(ceil(major/width)),1,8);
  // Match the second moment of a box, shrinking offsets to zero as
  // the two axes converge (the eigenvector is undefined at equality).
  float spacing = sqrt(max(0.0,major*major-width*width)/max(1,taps*taps-1));
  float2 stepUV = axis*spacing/desc.yz;
  float lod = log2(width);
  [loop] while (lod >= 1 && max(desc.y,desc.z)>1) {
    desc.x += 3*desc.y*desc.z;
    desc.yz = max(desc.yz/2,1);
    lod -= 1;
  }
  int3 next = desc;
  if (max(desc.y,desc.z)>1) {
    next.x += 3*desc.y*desc.z;
    next.yz = max(desc.yz/2,1);
  } else { taps = 1; lod = 0; }
  float3 sum = 0;
  [loop] for (int i=0;i<taps;++i) {
    float2 uv = h.uv + (i-0.5*(taps-1))*stepUV;
    float3 value = emissionLevel(desc,uv);
    if (lod>0) value = lerp(value,emissionLevel(next,uv),lod);
    sum += value;
  }
  GenMaterial m = g_materials[h.material];
  return sum * (m.emissionStrength/taps) * m.emission;
}
#endif
#endif
