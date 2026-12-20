// Only homogeneous dielectric paint. Keep the original proposals for
// partial blends, flakes, wet films, transmission and leaf scattering.
bool sampleablePaint(Mat m) {
  return m.coat==1 && m.metal==0 && m.leaf==0 && m.transmission<=.01 &&
         abs(m.coatF0-.04)<1e-5;
}

float paintSpecProbability(Mat m, float nv) {
  float4 e=walkEnergy(m.coatRough,nv);
  float r=1-e.x;
  float rho=saturate(max(m.albedo.x,max(m.albedo.y,m.albedo.z)));
  float substrate=e.x*rho*(1-e.w)/max(1-rho*e.w,1e-6);
  return clamp(r/max(r+substrate,1e-6),.05,.98);
}

float paintMultiProbability(float rough, float nv) {
  float4 e=walkEnergy(rough,nv);
  return clamp(e.y/max(1-e.x,1e-6),0,.8);
}

// Approximate projected M(mu) with a rationally warped cosine CDF.
// F(mu) = (c*mu/(1+(c-1)*mu))^2. No inverse-CDF texture.
float paintWarp(float rough) {
  return 1+.6/(rough*rough);
}

float paintGlossyPdf(float rough, float3 n, float3 wo, float3 wi, float3 h) {
  float nv=saturate(dot(n,wo)), nl=saturate(dot(n,wi));
  float singlePdf=.25*D_GGX(n,h,rough)*smithOverCos(nv,rough);
  float c=paintWarp(rough), d=1+(c-1)*nl;
  float multiPdf=c*c*nl/(PI_F*d*d*d);
#ifndef COAT_UNIFORM_PHI
  multiPdf*=coatAzimuth(rough,float2(nv,nl),dot(wo,wi)-nv*nl);
#endif
  return lerp(singlePdf,multiPdf,paintMultiProbability(rough,nv));
}

float3 samplePaintGlossy(float3 n, float3 wo, float rough, inout uint seed) {
  float nv=saturate(dot(n,wo));
  float choose=uniform01(seed);
  float2 u=random2(seed);
  if (choose>=paintMultiProbability(rough,nv))
    return reflect(-wo,glassNormal(n,wo,rough,u));

  float t=sqrt(u.x);
  float nl=t/(t+paintWarp(rough)*(1-t));
  float radial=sqrt(saturate(1-nl*nl));
  float q=coatPhaseScale(rough,float2(nv,nl))*radial*sqrt(saturate(1-nv*nv));
#ifdef COAT_UNIFORM_PHI
  q=0;
#endif
  // Map a uniform circle through (z-q)/(1-q*z). Use the real and
  // imaginary numerators and normalize to avoid cancellation near q=1.
  float s,c;
  sincos(2*PI_F*u.y,s,c);
  float2 az=normalize(float2((1+q*q)*c-2*q,(1-q*q)*s));
  float3 side=cross(n,wo);
  if (dot(side,side)<1e-14)
    side=cross(n,abs(n.z)<.99 ? float3(0,0,1) : float3(1,0,0));
  side=normalize(side);
  return nl*n+radial*(az.x*cross(side,n)+az.y*side);
}
