// Only opaque terrain blocks these rays. A refractive sheet crossing the
// light ray is not equivalent to a black occluder.
bool rockBlocked(float3 o,float3 d,float distanceLimit){
 RayDesc ray={o,.003,d,distanceLimit};
 RayQuery<RAY_FLAG_FORCE_NON_OPAQUE | RAY_FLAG_ACCEPT_FIRST_HIT_AND_END_SEARCH> q;
 q.TraceRayInline(world,RAY_FLAG_NONE,255,ray);
 while(q.Proceed()){
  if(q.CandidateType()==CANDIDATE_NON_OPAQUE_TRIANGLE &&
     geometry[3*q.CandidatePrimitiveIndex()].kind==0)q.CommitNonOpaqueTriangleHit();
 }
 return q.CommittedStatus()==COMMITTED_TRIANGLE_HIT;
}
float ambientAccess(float3 p,float3 n){
 if(iTime.z<1)return rockSky(p);
 float3 u=normalize(float3(1-n.x*n.x/(1+n.z),-n.x*n.y/(1+n.z),-n.x));
 float3 v=cross(n,u);
 float hits=0;
 [loop]for(int i=0;i<8;i++){
  float a=i*2.399963+.37;
  float r=(i+.5)/8;
  float3 d=sqrt(1-r)*n+sqrt(r)*(u*cos(a)+v*sin(a));
  if(rockBlocked(p+.012*n,d,1.1))hits++;
 }
 return 1-hits*.125;
}
float directAccess(float3 p,float3 n,float3 l){
 if(iTime.z<2)return shade(p,l);
 // The shading normal can point through an adjacent triangle on a crease.
 // Offset vertically too, while retaining blockers above the contact band.
 float3 o=p+n*.014+float3(0,0,.018);
 if(iTime.z<3)return rockBlocked(o,l,.42)?0:shade(p,l);
 // Integrate near and distant blockers together. Multiplying a hard
 // centre-ray shadow into this result would erase the penumbra.
 float3 u=normalize(cross(l,float3(0,0,1))),v=cross(l,u);
 float vis=0;
 [loop]for(int j=0;j<6;j++){
  float phi=j*2.399963;
  float3 d=normalize(l+.065*sqrt((j+.5)/6)*(u*cos(phi)+v*sin(phi)));
  if(!rockBlocked(o,d,9))vis++;
 }
 return vis/6;
}
float3 filmReturn(float3 p,float3 d){
 Hit h=shoot(p,d,4.8);
 if(h.kind<0)return lerp(float3(.035,.05,.06),float3(.42,.51,.64),smoothstep(.02,.4,d.z));
 return simpleHit(h,d);
}
