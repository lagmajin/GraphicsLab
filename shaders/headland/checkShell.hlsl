#include "path.hlsl"
[numthreads(8,8,1)]
void checkShell(uint3 id:SV_DispatchThreadID){
 float3 o=float3(((id.xy+.5)/iResolution.xy-.5)*dims,0)+eye*6;
 Hit h=shoot(o,-eye,16);
 Feature f=(Feature)0;
 if(h.kind==2)f.direct.r=1;
 if(h.kind==1){
  Hit b=immersed(h.p,refract(-eye,h.n,1/1.333),28);
  if(b.kind==3)f.direct.g=1;
 }
 features[id.x+1280*id.y]=f;
}
