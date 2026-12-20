// Unpolarized intensity per encounter. No phase memory between surfaces.
float2 slAmplitude(float a,float b,float ca,float cb) {
  float2 x=float2(a*ca,b*ca), y=float2(b*cb,a*cb);
  return (x-y)/max(x+y,1e-7);
}

float slReflectance(float ni,float nt,float ci,float lambda) {
  float sin2=ni*ni*saturate(1-ci*ci);
  if (sin2>=nt*nt) return 1;
  float ct=sqrt(saturate(1-sin2/(nt*nt)));
#ifdef PHOTO_FILM
  // Lossless quarter-wave layer on exposed surfaces only, design wavelength 550 nm.
  if (min(ni,nt)<1.001) {
    float nf=1.38;
    if (sin2>=nf*nf) return 1;
    float cf=sqrt(saturate(1-sin2/(nf*nf)));
    float2 a=slAmplitude(ni,nf,ci,cf);
    float2 b=slAmplitude(nf,nt,cf,ct);
    float2 interference=2*a*b*cos(3.14159265*550*cf/lambda);
    float2 power=(a*a+b*b+interference)/(1+a*a*b*b+interference);
    return saturate(.5*(power.x+power.y));
  }
#endif
  float2 r=slAmplitude(ni,nt,ci,ct);
  return .5*dot(r,r);
}

#ifdef PHOTO_GHOST
int slGhostPairIndex(float u) {
  int lo=0,hi=PHOTO_PAIRS-1;
  [loop] while (lo<hi) {
    int mid=(lo+hi)/2;
    if (u<photoPair[mid].z) hi=mid;
    else lo=mid+1;
  }
  return lo;
}
float4 slGhostPair(float u) {
  return photoPair[slGhostPairIndex(u)];
}
#endif
#ifdef PHOTO_STRAY
// x,y = two reflection faces, z = inverse probability, w = scatter flag.
float4 slStrayChoice(float u) {
#if defined(PHOTO_GHOST) && !defined(FORWARD_GHOST_RAYS)
  float pScatter=PHOTO_VEIL>0 ? .25 : 0;
  if (u>=pScatter) {
    u=(u-pScatter)/(1-pScatter);
    float4 choice=slGhostPair(u);
    return float4(choice.xy,choice.w/(1-pScatter),0);
  }
  return float4(-1,-1,4,1);
#else
  return float4(-1,-1,1,1);
#endif
}
#endif
