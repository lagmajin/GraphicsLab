// Reduced pupil model. All physical distances in this file are mm except
// scene-space ray origins and camera focusDistance, which use metres.
#ifdef LENS_PHOTO
#include "photo_lens.hlsli"
#endif
void slApplyBreathing(inout SlCamera c) {
#ifdef LENS_PHOTO
  float projection=(slSensorGap(c.focusDistance)+PHOTO_EP)/(PHOTO_D-PHOTO_C*PHOTO_EP);
  c.fNumber*=projection/c.focalLengthMm;
  c.focalLengthMm=projection;
#elif defined(LENS_FOCUS_POLY)
  // Chief-ray linear coefficient includes the focus-dependent projection.
  float focusQ=rcp(c.focusDistance);
  float projection=OPT_referenceFieldMm/OPT_ROW1.y;
  c.fNumber*=projection/c.focalLengthMm;
  c.focalLengthMm=projection;
#elif defined(LENS_BREATHING)
  // v/f = 1/(1-f/D) for unit extension. Preserve the entrance pupil.
  float factor=rcp(max(.001,1-OPT_breathing*.001*c.focalLengthMm/c.focusDistance));
  c.focalLengthMm*=factor;
  c.fNumber*=factor;
#endif
}

// Sample an equal-area fan of triangles. Conditional on its edge coordinate,
// squared radius is uniform. Clip that interval against a second circular stop
// and keep the surviving mass, including for an annular radial interval.
float2 slPupil(float2 u,float radius,float2 slope,out float weight) {
#ifdef LENS_IRIS
  float sector=u.x*OPT_blades;
  float stepAngle=6.28318530718/OPT_blades;
  float a=floor(sector)*stepAngle+radians(OPT_rotationDeg);
  float2 edge=lerp(float2(cos(a),sin(a)),float2(cos(a+stepAngle),sin(a+stepAngle)),frac(sector));
#else
  float angle=u.x*6.28318530718;
  float2 edge=float2(cos(angle),sin(angle));
#endif
  edge*=radius;
  float lo=0,hi=1;
#ifdef LENS_BARREL
  float2 center=slope*OPT_barrelDistanceMm;
  float A=dot(edge,edge), B=dot(edge,center);
  float C=dot(center,center)-OPT_barrelRadiusMm*OPT_barrelRadiusMm;
  float root=sqrt(max(0,B*B-A*C));
  lo=saturate((B-root)/max(A,1e-12));
  hi=saturate((B+root)/max(A,1e-12));
#endif
  weight=max(0,hi*hi-lo*lo);
  return edge*sqrt(lo*lo+weight*u.y);
}

void slOpticalRay(SlCamera c,float2 pixel,float2 resolution,float2 lensU,float color,
                  out float3 origin,out float3 direction,out float weight) {
#ifdef LENS_PHOTO
  slPhotoRay(c,pixel,resolution,lensU,int(color+1),float4(-1,-1,1,0),origin,direction,weight);
#else
  float3 fwd,right,up;
  slCameraBasis(c,fwd,right,up);
  float3 chief=slCameraRay(c,pixel,resolution);
  float2 slope=float2(dot(chief,right),dot(chief,up))/max(1e-5,dot(chief,fwd));
  float2 aperture=slPupil(lensU,1000*slApertureRadius(c),slope,weight);
  float2 p=aperture/OPT_referenceRadiusMm;
  float2 h=(pixel-.5*resolution)*float2(1,-1)*(c.sensorHeightMm/resolution.y/OPT_referenceFieldMm);
#ifdef LENS_COMPOUND
  // Absolute slope at the front vertex plane. Basis order matches compound_lens.py.
#ifdef LENS_FOCUS_POLY
  float focusQ=rcp(c.focusDistance);
#endif
  int channel=int(color+1);
  float a=dot(p,p), b=dot(p,h), d=dot(h,h);
  float2 w0=float2(OPT_ROW0[channel],OPT_ROW1[channel]);
  float2 wa=float2(OPT_ROW2[channel],OPT_ROW3[channel]);
  float2 wb=float2(OPT_ROW4[channel],OPT_ROW5[channel]);
  float2 wd=float2(OPT_ROW6[channel],OPT_ROW7[channel]);
  wa+=a*float2(OPT_ROW8[channel],OPT_ROW9[channel])
     +b*float2(OPT_ROW10[channel],OPT_ROW11[channel])
     +d*float2(OPT_ROW12[channel],OPT_ROW13[channel]);
  wb+=b*float2(OPT_ROW14[channel],OPT_ROW15[channel])
     +d*float2(OPT_ROW16[channel],OPT_ROW17[channel]);
  wd+=d*float2(OPT_ROW18[channel],OPT_ROW19[channel]);
  float2 w=w0+a*wa+b*wb+d*wd;
  slope=p*w.x+h*w.y;
#else
  float2 error=0;
#ifdef LENS_ABERRATIONS
  // Gradient of a scalar Seidel-like pupil polynomial, in milliradians.
  float pp=dot(p,p), ph=dot(p,h);
  error=OPT_spherical*pp*p+OPT_coma*(pp*h+2*ph*p)
       +OPT_astigmatism*ph*h+OPT_fieldCurvature*dot(h,h)*p;
#endif
#ifdef LENS_CHROMATIC
  error+=color*(OPT_axialColor*p+OPT_lateralColor*h);
#endif
  slope+=.001*(error-aperture/max(c.focusDistance,.001));
#endif
  origin=c.position+.001*(right*aperture.x+up*aperture.y);
  direction=normalize(fwd+right*slope.x+up*slope.y);
#endif
}
