// Rows: five materials x four roughnesses x four view cosines.
// Each column is an independent batch. Integrate the actual shader via MIS.
float3 whiteFurnace(uint2 pixel) {
  uint kind=pixel.y/16;
  float rough=float4(.25,.5,.65,1)[(pixel.y/4)%4];
  float mu=float4(.1,.35,.7,1)[pixel.y%4];
#ifdef COAT_HOLDOUT
  rough=float4(.28,.47,.72,.91)[(pixel.y/4)%4];
  mu=float4(.075,.23,.56,.92)[pixel.y%4];
#endif
  Mat m=(Mat)0;
  m.albedo=kind==0 ? 0 : (kind==3 ? float3(.94,.42,.14) :
            (kind==4 ? float3(.65,.62,.55) : 1));
  m.metal=(kind==2 || kind==3) ? 1 : 0;
  m.f0=lerp(.04.xxx,m.albedo,m.metal);
  m.rough=rough;
  m.baseAlpha=rough*rough;
  float3 wo=float3(sqrt(1-mu*mu),0,mu), n=float3(0,0,1);
#ifdef LAYERED_BSDF
  m.coat=1;
  m.coatRough=rough;
  m.coatF0=.04;
  m.metal=0;
  if (kind==2) m.albedo=float3(.65,.35,.1);
#endif
  float3 sum=0;
#ifdef COAT_DIRECTIONS
  // Fixed outgoing direction. Reciprocity gives flux for its reverse.
  // Mirror the azimuth around the incidence plane and integrate 8x8 bins.
  if (kind>=3) return 0;
  uint bin=pixel.x%64;
  float cosine=((bin/8)+(pixel.x/64+.5)/(iResolution.x/64))/8;
  float radial=sqrt(1-cosine*cosine);
  [loop] for (int j=0;j<SAMPLES;++j) {
    float phi=((bin%8)+(j+.5)/SAMPLES)*(PI_F/8);
    float3 wi=float3(radial*cos(phi),radial*sin(phi),cosine);
    sum+=evalBSDFFull(n,m,wo,wi);
  }
  return sum*(cosine*2*PI_F/(64*SAMPLES));
#else
  uint rng=hash(1+pixel.x+pixel.y*uint(iResolution.x));
  [loop] for (int j=0;j<SAMPLES;++j) {
#ifdef LAYERED_BSDF
    if (kind==3) {
      // Parallel lossless slab. Count all orders up to the path depth cap.
      float3 ray=-wo;
      bool inside=false;
      [loop] for (int k=0;k<=MAX_BOUNCES;++k) {
        float3 face=ray.z<0 ? n : -n;
        float eta=inside ? 1.5 : 1/1.5;
        if (uniform01(rng)<fresnelDielectric(-dot(ray,face),eta))
          ray=reflect(ray,face);
        else {
          ray=refract(ray,face,eta);
          inside=!inside;
        }
        if (!inside) {
          sum+=ray.z>0 ? float3(1,0,0) : float3(0,1,length(ray+wo));
          break;
        }
      }
      continue;
    }
    if (kind==4) {
      float3 micro=glassNormal(n,wo,rough,random2(rng));
      bool reflected=uniform01(rng)<fresnelDielectric(saturate(dot(wo,micro)),1/1.5);
      float3 outDir=reflected ? reflect(-wo,micro) : refract(-wo,micro,1/1.5);
      float mask=glassMask(n,outDir,rough,reflected);
      sum+=mask*(reflected ? float3(1,0,0) : float3(0,1,abs(outDir.z)));
      continue;
    }
#endif
    float3 wi;
    float specProb=.5;
#ifdef COAT_SAMPLING
    specProb=paintSpecProbability(m,mu);
    if ((j+uniform01(rng))/SAMPLES<specProb)
      wi=samplePaintGlossy(n,wo,rough,rng);
    else wi=cosineDirection(n,random2(rng));
#else
    if ((j&1)==0) {
      float3 h=sampleGgxNormal(n,rough,rng);
      if (dot(wo,h)<=0) continue;
      wi=reflect(-wo,h);
    } else wi=cosineDirection(n,random2(rng));
#endif
    if (wi.z<=0) continue;
    float pdf=bsdfPdf(n,m,wo,wi,specProb);
    sum+=evalBSDFFull(n,m,wo,wi)*(wi.z/max(pdf,1e-20));
  }
  return sum/SAMPLES;
#endif
}
