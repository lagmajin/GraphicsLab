// Secondary rays in the camera-independent height fields, in metres.
// Return a negative distance for a miss; never extend the clamped bed at the edges.
float traceSurface(float3 o,float3 dir,uint layer,float limit,float bias){
 float lo=0;
 [loop]for(int j=0;j<96;j++){
  float hi=min(limit,bias+.058*j);
  float3 p=o+hi*dir;
  if(any(abs(p.xy)>float2(13.48,10.08))||p.z>3.3)return -1;
  if(p.z<=heightAt(p.xy,layer)){
   [unroll]for(int k=0;k<5;k++){
    float mid=.5*(lo+hi);
    float3 q=o+dir*mid;
    if(q.z>heightAt(q.xy,layer))lo=mid;else hi=mid;
   }
   return .5*(lo+hi);
  }
  if(hi>=limit)break;
  lo=hi;
 }
 return -1;
}

// Directional horizon on the surrounding bed, integrated over eight azimuths.
float rockSky(float3 p){
 float sum=0;
 [loop]for(int i=0;i<8;i++){
  float a=.78539816*i+.18;
  float2 v=float2(cos(a),sin(a));
  float horizon=0;
  float d=.10;
  [unroll]for(int j=0;j<6;j++){
   horizon=max(horizon,(heightAt(p.xy+d*v,0)-p.z-.025)/d);
   d*=1.87;
  }
  sum+=1/(1+horizon*horizon);
 }
 return sum*.125;
}

// Linear radiance at a secondary hit. No recursive specular bounces.
float3 bounceRock(float3 q,float3 l,float wet){
 float3 normal=normalize(float3(-slopeAt(q.xy,0),1));
 float light=shade(q,l)*saturate(dot(normal,l));
 float grain=fb(q.xy*6+q.z);
 return lerp(float3(.105,.098,.092),float3(.042,.043,.047),wet)
        *(.65+.7*grain)*(float3(.29,.35,.44)*(.45+.55*normal.z)+light*float3(1.32,1.17,1.04));
}
