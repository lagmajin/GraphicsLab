// Mean direction and variance of unit normals. The distribution is baked
// independently of the base color and material roughness layers.
struct NormalKernel {
  float lod;
  float2 offset;
  int taps;
  float blend;
};

#ifdef SPECULAR_NORMAL_AA
NormalKernel normalKernel(Hit h, float3 ray, RayFootprint f, float scale) {
  NormalKernel k = (NormalKernel)0;
  uint width,height,levels;
  SandAtlas.GetDimensions(0,width,height,levels);
  if (levels<2 || height<3) return k;
  float3 n = h.n, gu = 0, gv = 0;
  float2 u = 0, v = 0;
  if (h.object >= GEN_OBJECT_COUNT) {
    GenTriangle t = loadGenTriangle(h.object-GEN_OBJECT_COUNT);
    triangleBasis(t,n,gu,gv);
    u = t.uv1-t.uv0;
    v = t.uv2-t.uv0;
  }
  float3 px = surfaceStep(f.px,f.dx,h.t,ray,n);
  float3 py = surfaceStep(f.py,f.dy,h.t,ray,n);
  float2 x, y;
  if (h.object >= GEN_OBJECT_COUNT) {
    x = dot(px,gu)*u+dot(px,gv)*v;
    y = dot(py,gu)*u+dot(py,gv)*v;
  } else {
    GenObject o = g_objects[h.object];
    x = analyticUVStep(h,px,px/max(o.radius,1e-6),o.type);
    y = analyticUVStep(h,py,py/max(o.radius,1e-6),o.type);
  }
  float2 res = float2(width,height/3);
  float major,minor;
  float2 axis;
  ellipseAxes(x*scale*res,y*scale*res,major,minor,axis);
  // Ignore magnification and transition continuously onto the first
  // statistics level. Limit anisotropic sampling to four evaluations.
  if (major<=2) return k;
  float span = max(2.0,max(minor,major/4));
  k.taps = clamp(int(ceil(major/span)),1,4);
  float spacing = sqrt(max(0.0,major*major-span*span)/max(1,k.taps*k.taps-1));
  k.offset = axis*spacing/res;
  k.lod = min(log2(span),float(levels-1));
  k.blend = smoothstep(2.0,4.0,major);
  return k;
}

// Only the first floor(layerHeight/2^level) rows of each higher level
// contain statistics. Wrap the two edge rows inside that region.
float3 meanAt(float2 uv, int level) {
  uint width,height,levels;
  SandAtlas.GetDimensions(level,width,height,levels);
  float rows = max(1.0,floor(float(height)/3));
  float2 tile = frac(uv);
  float row = tile.y*rows-0.5;
  float4 m;
  if (row<0 || row>rows-1) {
    float4 last = SandAtlas.SampleLevel(SandSamp,float2(tile.x,(rows-0.5)/height),level);
    float4 first = SandAtlas.SampleLevel(SandSamp,float2(tile.x,0.5/height),level);
    m = lerp(last,first,frac(row));
  } else {
    m = SandAtlas.SampleLevel(SandSamp,float2(tile.x,tile.y*rows/height),level);
  }
  return normalize(m.xyz*2-1)*sqrt(saturate(1-m.w*m.w));
}

float3 filteredNormal(NormalKernel k, float2 uv, float3 base, float3 tangent, out float variance) {
  variance = 0;
  if (k.blend<=0) return atlasNormal(uv,base,tangent);
  float3 mean = 0;
  int level = int(k.lod);
  [loop] for (int j=0;j<k.taps;++j) {
    float2 pos = uv+(j-0.5*(k.taps-1))*k.offset;
    float3 a = meanAt(pos,level);
    if (frac(k.lod)>0) a = lerp(a,meanAt(pos,level+1),frac(k.lod));
    mean += a;
  }
  mean /= k.taps;
  variance = k.blend*saturate(1-dot(mean,mean));
  float3 n = atlasToWorld(mean,base,tangent);
  if (k.blend<1) n = normalize(lerp(atlasNormal(uv,base,tangent),n,k.blend));
  return n;
}

#endif

// GGX uses alpha = roughness^2. This is a bounded lobe-width fit,
// not a claim that the GGX slope distribution has a finite variance.
float normalRoughness(float roughness, float variance) {
  if (variance<=1e-6) return roughness;
  float alpha = roughness*roughness;
  return sqrt(sqrt(saturate(alpha*alpha + min(0.25,variance))));
}
