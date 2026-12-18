// Packed triplanar gradients: positive V points up, image rows down.
StructuredBuffer<uint2> cliffMap:register(t5);
float4 cliffUnpack(uint u){return float4(u&255,(u>>8)&255,(u>>16)&255,u>>24)/255.;}
struct Cliff {float3 bump,tint;float rough,cavity;};
Cliff cliffAt(float3 p,float3 face){
 float3 w=face*face;w*=w;w/=max(.00001,w.x+w.y+w.z);
 float3 g=0;float4 channels=0,colour=0;
 [unroll]for(int axis=0;axis<3;axis++){
  float2 uv=axis==0?p.yz:axis==1?p.xz:p.xy;
  float2 tex=frac(uv*float2(1,-1)/3.2)*512;
  int2 ij=int2(tex);float2 a=frac(tex);
  float4 m=0,c=0;
  [unroll]for(int k=0;k<4;k++){
   int2 q=(ij+int2(k&1,k>>1))&511;
   uint2 x=cliffMap[q.x+512*q.y];
   float weight=(k&1?a.x:1-a.x)*(k&2?a.y:1-a.y);
   m+=weight*cliffUnpack(x.x);c+=weight*cliffUnpack(x.y);
  }
  float2 slope=(m.xy*2-1);
  g+=w[axis]*(axis==0?float3(0,slope):axis==1?float3(slope.x,0,slope.y):float3(slope,0));
  channels+=w[axis]*m;colour+=w[axis]*c;
 }
 Cliff r;
 r.bump=g-face*dot(face,g);
 r.rough=saturate(.51+3.3*(channels.z-.818));
 r.cavity=saturate(2.5*(.94-channels.w)+.44*(.57-colour.w));
 r.tint=clamp(pow(colour.rgb/float3(.513,.412,.315),2.2),.38,1.85);
 return r;
}
