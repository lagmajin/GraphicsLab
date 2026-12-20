// Bin the projected GGX distribution in equal-probability slope coordinates.
// Eight equiprobable azimuth sectors per ring, one randomly occupied per cell.
// Smooth periodic tent over sector boundaries with integral one in expectation.
float flakeCell(int2 cell,float ring,float angle) {
  uint key=hash(asuint(cell.x)^hash(asuint(cell.y)));
  uint k=uint(floor(ring));
  float2 centers=float2(hash(key^hash(k))>>8,hash(key^hash(k+1u))>>8)/16777216.0;
  float2 dist=abs(frac(centers-angle+.5)-.5);
  float2 peak=8*saturate(1-8*dist);
  return lerp(peak.x,peak.y,frac(ring));
}
float flakeGain(Mat m,float3 n,float3 h,float rough) {
  if(m.flake.w<=0) return 1;
  float3 axis=abs(n.y)<.9 ? float3(0,1,0) : float3(1,0,0);
  float3 u=normalize(cross(n,axis)), v=cross(n,u);
  float2 slope=float2(dot(h,u),dot(h,v));
  float s2=dot(slope,slope);
  float a=max(rough*rough,1e-4);
  float ring=12*s2/max(s2+a*a*saturate(1-s2),1e-10);
  float angle=atan2(slope.y,slope.x+1e-12)/(2*PI_F);
  float2 p=m.flake.xy;
  int2 cell=int2(floor(p));
  float2 w=smoothstep(0,1,frac(p));
  float g=lerp(lerp(flakeCell(cell,ring,angle),flakeCell(cell+int2(1,0),ring,angle),w.x),
               lerp(flakeCell(cell+int2(0,1),ring,angle),flakeCell(cell+1,ring,angle),w.x),w.y);
  return lerp(1,g,m.flake.w*smoothstep(.001,.2,ring));
}
