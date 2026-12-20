// Static rest geometry. Vertex motion is evaluated at the ray's shutter
// time. Both horizontal components are bounded by windAmplitude, matching
// the swept boxes built in gen_scene.ps1.
#ifdef WIND_DEFORMATION
float3 windVertex(float3 p, float2 uv, float4 params, float time) {
  float h = params.w > 0 ? saturate(1-uv.y) : saturate((p.y-params.y)*params.z);
  float2 dir = normalize(windField.xy);
  float2 side = float2(-dir.y,dir.x);
  float phase = 2*PI_F*(windField.z*time - dot(dir,p.xz)/windField.w);
  float gust = .68*sin(phase) + .19*sin(1.71*phase + dot(side,p.xz)*1.9);
  float flutter = .13*sin(3.17*phase + 2.6*p.y);
  p.xz += params.x*h*h*(dir*gust + side*flutter);
  return p;
}
#endif

GenTriangle triangleAtTime(int index, float time) {
  GenTriangle t = loadGenTriangle(index);
#ifdef WIND_DEFORMATION
  float4 params = windMaterial[t.material];
  [branch] if (params.x > 0) {
    float3 oldFace = cross(t.p1-t.p0,t.p2-t.p0);
    t.p0 = windVertex(t.p0,t.uv0,params,time);
    t.p1 = windVertex(t.p1,t.uv1,params,time);
    t.p2 = windVertex(t.p2,t.uv2,params,time);
    // Rotate smooth normals together with the triangle, preserving their
    // signs and avoiding a change to the rest mesh's shading convention.
    float3 newFace = cross(t.p1-t.p0,t.p2-t.p0);
    float3 a = oldFace*rsqrt(max(dot(oldFace,oldFace),1e-30));
    float3 b = newFace*rsqrt(max(dot(newFace,newFace),1e-30));
    float3 v = cross(a,b);
    float s = rcp(max(1+dot(a,b),1e-6));
    t.n0 += cross(v,t.n0) + s*cross(v,cross(v,t.n0));
    t.n1 += cross(v,t.n1) + s*cross(v,cross(v,t.n1));
    t.n2 += cross(v,t.n2) + s*cross(v,cross(v,t.n2));
  }
#endif
  return t;
}
