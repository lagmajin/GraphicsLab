// Each descriptor spans independently packed mips. Resolve all four taps
// inside that mip so no sampler can cross into a neighboring material.
int pbrWrap(int x, int size, int mode) {
  if (mode == 1) return clamp(x, 0, size - 1);
  int period = mode == 2 ? size * 2 : size;
  int k = x - int(floor(float(x) / period)) * period;
  return mode == 2 ? min(k, period - 1 - k) : k;
}

float4 pbrTap(int4 r, int2 xy, int wrap, bool color) {
  int2 p = int2(pbrWrap(xy.x, r.z, wrap & 3), pbrWrap(xy.y, r.w, wrap >> 2));
  float4 t = SandAtlas.Load(int3(r.xy + p, 0));
  if (color) {
    float3 hi = pow((t.rgb + .055) / 1.055, 2.4);
    t.rgb = lerp(t.rgb / 12.92, hi, step(.04045, t.rgb));
  }
  return t;
}

float4 pbrLevel(int4 desc, int level, float2 uv, bool color) {
  int4 r = pbr_rects[desc.x + level];
  float2 p = uv * float2(r.zw);
  if (desc.w != 0) return pbrTap(r, int2(floor(p)), desc.z, color);
  int2 base = int2(floor(p - .5));
  float2 f = frac(p - .5);
  float4 a = pbrTap(r,base,desc.z,color);
  float4 b = pbrTap(r,base+int2(1,0),desc.z,color);
  float4 c = pbrTap(r,base+int2(0,1),desc.z,color);
  float4 d = pbrTap(r,base+int2(1,1),desc.z,color);
  return lerp(lerp(a,b,f.x),lerp(c,d,f.x),f.y);
}


// Columns of the local screen-to-UV Jacobian, expressed in texels
// separately for each image. The left singular vectors orient the filter.
float4 pbrFilter(int4 desc, float2 uv, float4 span, bool color) {
  float2 res = float2(pbr_rects[desc.x].zw);
  float2 gu = span.xz * res.x, gv = span.yw * res.y;
  float xx = dot(gu,gu), yy = dot(gv,gv), xy = dot(gu,gv);
  float disc = length(float2(xx-yy,2*xy));
  float major2 = .5*(xx+yy+disc);
  float major = sqrt(major2);
  // det(J)/major avoids cancellation for thin footprints.
  float minor = abs(gu.x*gv.y-gu.y*gv.x)/max(major,1e-10);
  float width = max(1.0,max(minor,major/float(PBR_MAX_ANISO)));
  int taps = clamp(int(ceil(major/width)),1,PBR_MAX_ANISO);
  float2 axis = xx >= yy ? float2(major2-yy,xy) : float2(xy,major2-xx);
  axis /= max(length(axis),1e-12);
  float2 delta = axis * (major/taps) / res;
  float lod = min(log2(width),float(desc.y-1));
  int mode = desc.w;
  desc.w = (major > 1.0 ? (mode >> 1) : mode) & 1;
  if ((mode & 4) != 0) lod = 0;
  if ((mode & 8) != 0) lod = floor(lod+.5);
  int a = int(lod);
  float4 total = 0;
  [loop] for (int i=0; i<taps; ++i) {
    float2 at = uv + (i-.5*(taps-1))*delta;
    float4 tex = pbrLevel(desc,a,at,color);
    [branch] if (frac(lod) > 0)
      tex = lerp(tex,pbrLevel(desc,min(a+1,desc.y-1),at,color),frac(lod));
    total += tex;
  }
  return total / taps;
}

float4 pbrRead(int id, float2 uv, float4 span, bool color) {
  return pbrFilter(pbr_textures[max(0,id)],uv,span,color);
}

float pbrAlpha(int id, float2 uv, GenTriangle tri, float3 ray, float footprint) {
#ifdef ALPHA_COVERAGE_MIPS
  // Project the camera pixel into the candidate plane before accepting
  // the hit. Other ray types have no primary camera footprint.
  [branch] if (footprint > 0) {
    float3 n, gu, gv;
    triangleBasis(tri,n,gu,gv);
    float3 tx = normalize(cross(ray,abs(ray.y)<.95 ? float3(0,1,0) : float3(1,0,0)));
    float3 dx = surfaceStep(0,tx,footprint,ray,n);
    float3 dy = surfaceStep(0,cross(ray,tx),footprint,ray,n);
    float2 a = tri.uv1-tri.uv0, b = tri.uv2-tri.uv0;
    float4 span = float4(a*dot(gu,dx)+b*dot(gv,dx),a*dot(gu,dy)+b*dot(gv,dy));
    int4 maskDesc = pbr_textures[id];
    maskDesc.y = min(maskDesc.y,1+int(pbr_alpha[tri.material].z));
    return pbrFilter(maskDesc,uv,span*ALPHA_COVERAGE_MIPS,false).a;
  }
#endif
  int4 desc = pbr_textures[id];
  desc.w &= 1;
  return pbrLevel(desc,0,uv,false).a;
}

void mapGltf(inout Mat m, inout Hit h, float3 ray, RayFootprint cone, float time) {
  if (h.object < GEN_OBJECT_COUNT) return;
  PbrBinding maps = pbr_bindings[h.material];
  int4 s = maps.surface, l = maps.layers;
  if (all(s < 0) && all(l < 0)) return;
  GenTriangle tri = triangleAtTime(h.object - GEN_OBJECT_COUNT,time);
  float3 a = tri.p1-tri.p0, b = tri.p2-tri.p0;
  float2 u = tri.uv1-tri.uv0, v = tri.uv2-tri.uv0;
  float3 face = cross(a,b);
  float invArea2 = rcp(max(dot(face,face),1e-24));
  float3 ga = cross(b,face)*invArea2, gb = cross(face,a)*invArea2;
  float3 n = face*sqrt(invArea2);
  float3 dx = surfaceStep(cone.px,cone.dx,h.t,ray,n);
  float3 dy = surfaceStep(cone.py,cone.dy,h.t,ray,n);
  float4 span = float4(u*dot(ga,dx)+v*dot(gb,dx),u*dot(ga,dy)+v*dot(gb,dy));
  if (s.x >= 0) m.albedo *= pbrRead(s.x,h.uv,span,true).rgb;
  float3 orm = 1;
  if (s.z >= 0) {
    orm = pbrRead(s.z,h.uv,span,false).rgb;
    m.rough *= orm.g;
    m.metal *= orm.b;
  }
  if (s.w >= 0) {
    float ao = orm.r;
    [branch] if (s.w != s.z) ao = pbrRead(s.w,h.uv,span,false).r;
    m.ao = lerp(1.0,ao,maps.strength.y);
  }
  if (l.x >= 0) m.coat *= pbrRead(l.x,h.uv,span,false).r;
  if (l.y >= 0) m.coatRough = max(.065,m.coatRough*pbrRead(l.y,h.uv,span,false).g);
  if (l.z >= 0) m.transmission *= pbrRead(l.z,h.uv,span,false).r;
  if (l.w >= 0) m.leaf *= pbrRead(l.w,h.uv,span,false).a;
  float det = u.x*v.y-u.y*v.x;
  if (s.y >= 0 && abs(det) > 1e-10) {
    float3 tn = pbrRead(s.y,h.uv,span,false).xyz * 2 - 1;
    // Approximate unresolved normal variance from the filtered vector.
    // Subtract the 8-bit quantization floor to avoid blurring flat normals.
#ifdef GLTF_NORMAL_AA
    m.normalVariance = clamp((1-dot(tn,tn)-.012)*maps.strength.x*maps.strength.x,0,.25);
#endif
    tn.xy *= maps.strength.x;
    tn.y *= sign(det * dot(face,h.n));
    float3 mapped = atlasToWorld(tn,h.n,h.tangent);
    if (dot(mapped,ray)*dot(h.n,ray) > 0) h.n = mapped;
  }
  m.baseAlpha = m.rough*m.rough;
  m.rough = normalRoughness(m.rough,m.normalVariance);
  m.f0 = lerp(float3(.04,.04,.04),m.albedo,m.metal);
}
