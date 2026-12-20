// Millimetres, sensor-to-scene. Camera origin is the front vertex plane.
float slSensorGap(float distanceM) {
  float q=.001/distanceM;
  return -(PHOTO_D+q*PHOTO_B)/(PHOTO_C+q*PHOTO_A);
}

#ifdef PHOTO_FRESNEL
#include "lens_flare.hlsli"
#endif

// travel +1 from sensor, -1 from scene. Reflection order follows travel.
bool slWalkLens(inout float3 o,inout float3 d,float radius,int channel,float4 route,
                int travel,inout float throughput) {
  int stepDir=travel;
  int j=travel>0 ? 0 : PHOTO_N-1;
  int reflections=0;
  [loop] for(int hop=0;hop<3*PHOTO_N && j>=0 && j<PHOTO_N;hop++,j+=stepDir) {
    float z=photoFace[j].x, r=photoFace[j].y;
    if (r==0) {
      float t=(z-o.z)/d.z;
      if (t<=0) return false;
      o+=t*d;
      float limit=PHOTO_STOP*radius;
      if (dot(o.xy,o.xy)>limit*limit) return false;
      continue;
    }
    float3 v=o-float3(0,0,z+r);
    float b=dot(v,d);
    float3 perp=cross(v,d);
    float disc=r*r-dot(perp,perp);
    if (disc<=0) return false;
    float t=-b-stepDir*sign(r)*sqrt(disc);
    if (t<=0) return false;
    float3 normal=(v+t*d)/r;
    o+=t*d;
    float eta=photoRatio[j][channel];
#ifdef PHOTO_FRESNEL
    float ni=photoMedium[j][channel];
    if (stepDir<0) {
      ni/=eta;
      eta=rcp(eta);
      normal=-normal;
    }
    float ci=-dot(normal,d);
    if (ci<=0) return false;
    float R=slReflectance(ni,ni/eta,saturate(ci),photoWave[channel]);
    if ((reflections==0 && j==int(route.x)) || (reflections==1 && j==int(route.y))) {
      d=reflect(d,normal);
      throughput*=R;
      stepDir=-stepDir;
      reflections++;
    } else {
      d=refract(d,normal,eta);
      throughput*=1-R;
    }
#else
    d=refract(d,normal,eta);
#endif
    if (d.z*stepDir<=1e-5 || throughput<=0) return false;
    d=normalize(d);
  }
  if (j!=(travel>0 ? PHOTO_N : -1) || (route.x>=0 && reflections!=2)) return false;
#ifdef PHOTO_FRESNEL
  throughput*=route.z*(route.w>0 ? PHOTO_VEIL : 1-PHOTO_VEIL);
#endif
  return true;
}

void slPhotoRay(SlCamera c,float2 pixel,float2 resolution,float2 u,int channel,float4 route,
                out float3 origin,out float3 direction,out float weight) {
  float3 fwd,right,up;
  slCameraBasis(c,fwd,right,up);
  origin=c.position;
  direction=fwd;
  weight=0;
  float gap=slSensorGap(c.focusDistance);
  float radius=1000*slApertureRadius(c);
  float2 sensor=(pixel-.5*resolution)*float2(-1,1)*(c.sensorHeightMm/resolution.y);
  // A disk around the paraxial exit pupil bounds the proposal, not the actual iris.
  // The apparent pupil shifts most near frame corners. Keep extra margin
  // there, especially for small apertures, without wasting central samples.
  float h2=dot(sensor,sensor)/256;
  float pad=1.12+.23*h2*h2;
  // Double reflections can reach the sensor from outside the direct pupil.
  if (route.x>=0) pad=max(pad,2.0);
  float2 pupil=slSampleDisk(u)*(pad*PHOTO_EXIT*radius);
  float3 o=float3(sensor,-gap);
  float3 d=normalize(float3(pupil-sensor,gap+PHOTO_EP));
  float throughput=pad*pad*d.z*d.z*d.z*d.z;
  if (!slWalkLens(o,d,radius,channel,route,1,throughput)) return;
  float2 front=o.xy+(PHOTO_FRONT-o.z)*d.xy/d.z;
  origin=c.position+.001*(front.x*right+front.y*up);
  direction=normalize(right*d.x+up*d.y+fwd*d.z);
  weight=throughput;
}
