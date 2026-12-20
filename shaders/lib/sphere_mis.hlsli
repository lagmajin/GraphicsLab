// Directional PDFs use solid angle at the offset ray origin. One light
// sample per sphere and one BSDF sample compete only on first-hit paths.
float bsdfPdf(float3 n, Mat m, float3 wo, float3 wi, float specProb) {
  float3 halfDir = wo + wi;
  float len2 = dot(halfDir, halfDir);
  if (len2 <= 1e-14 || dot(n, wi) <= 0) return 0;
  float3 h = halfDir * rsqrt(len2);
  float vh = dot(wo, h);
  float glossy = vh > 0 ? D_GGX(n, h, m.rough) * saturate(dot(n, h)) / (4.0 * vh) : 0;
#ifdef COAT_SAMPLING
  if (sampleablePaint(m))
    glossy=paintGlossyPdf(m.coatRough,n,wo,wi,h);
  else
#endif
  if (m.coat > 0 && vh > 0) {
    float coatPdf = D_GGX(n,h,m.coatRough) * saturate(dot(n,h)) / (4.0 * vh);
    glossy = lerp(glossy, coatPdf, 0.5 * m.coat);
  }
  float diffuse = (1.0 - m.leaf) * saturate(dot(n, wi)) / PI_F;
#ifdef PATH_GUIDING
  diffuse *= pgPdfRatio(n,wi);
#endif
  return lerp(diffuse, glossy, specProb);
}

float powerWeight(float selected, float other) {
  float scale = max(max(selected, other), 1e-30);
  float2 q = float2(selected, other) / scale;
  return q.x * q.x / max(dot(q, q), 1e-30);
}

#ifdef PRODUCT_CANDIDATES
// Resample the original MIS estimator, not its PDF. Conditional on the
// candidate set we recover its arithmetic mean with one visibility test.
struct ProductSample {
  float3 wi, value;
  float total, selected, firstWeight;
  int object;
};

void offerProduct(inout ProductSample r, float3 wi, float3 value, int object,
                  inout uint rng, int trial) {
  float w=max(abs(value.x),max(abs(value.y),abs(value.z)));
  if (trial==0) r.firstWeight=w;
  if (w<=0) return;
  r.total+=w;
  if (uniform01(rng)*r.total<w || r.selected==0) {
    r.wi=wi;
    r.value=value;
    r.selected=w;
    r.object=object;
  }
}

#ifndef ADAPTIVE_PRODUCT
uint productBudget(Mat m, uint family, float spread) { return PRODUCT_CANDIDATES; }
void productObserve(uint family, float w) {}
#endif
float3 productEstimate(ProductSample r, uint count) {
  return (r.value/r.selected)*(r.total/count);
}
#endif

// Stable 1-cos(thetaMax), also for small distant lights. Skip interior
// points: only BSDF sampling is used there.
float sphereCone(float3 origin, GenObject light) {
  float3 v = light.center - origin;
  float d2 = dot(v, v);
  float r2 = light.radius * light.radius;
  if (d2 <= r2 || r2 <= 0) return 0;
  float sin2 = r2 / d2;
  return sin2 / (1.0 + sqrt(saturate(1.0 - sin2)));
}

float3 sampleEmitters(float3 origin, float3 n, float3 wo, Mat m, float specProb,
                      float time, uint seed, bool hasContinuation, RayFootprint cone) {
  float3 sum = 0;
  [loop] for (int i = 0; i < GEN_OBJECT_COUNT; ++i) {
    GenObject light = slObjectAt(i,time);
    if (light.type != 0) continue;
    GenMaterial source = g_materials[light.material];
    if (source.emissionStrength <= 0) continue;
    float span = sphereCone(origin, light);
    if (span <= 0) continue;
    float3 axis = normalize(light.center - origin);
    float3 t = normalize(cross(axis, abs(axis.z) < 0.99 ? float3(0,0,1) : float3(0,1,0)));
#ifdef PRODUCT_CANDIDATES
    ProductSample r=(ProductSample)0;
    uint rng=hash(seed ^ 0xc2f149d5u);
    uint count=productBudget(m,0,saturate(4*sqrt(span)));
    [loop] for (int k=0;k<count;++k) {
#endif
    float2 u = random2(seed);
    float z = span * u.x;
    float phi = 2.0 * PI_F * u.y;
    float3 wi = axis * (1.0 - z) + sqrt(z * (2.0 - z)) *
                (t * cos(phi) + cross(axis, t) * sin(phi));
    float cosine = dot(n, wi);
    if (cosine <= 0) continue;
#ifdef PRODUCT_CANDIDATES
    float pdf=1/(2*PI_F*span);
    float mis=hasContinuation ? powerWeight(pdf,bsdfPdf(n,m,wo,wi,specProb)) : 1;
    offerProduct(r,wi,evalBSDFFull(n,m,wo,wi)*(cosine*mis/pdf),i,rng,k);
    }
    productObserve(0,r.firstWeight);
    if (r.selected<=0) continue;
    Hit hit=traceTarget(origin,r.wi,time,false,i);
    if (hit.object==i)
      sum+=productEstimate(r,count)*pathEmission(hit,r.wi,cone)*fogTransmittance(origin,r.wi,hit.t);
#else
    // A dielectric on this segment belongs to a different, refracted path.
    Hit hit = traceTarget(origin, wi, time, false, i);
    if (hit.object != i) continue;
    float pdf = 1.0 / (2.0 * PI_F * span);
    float weight = hasContinuation ? powerWeight(pdf, bsdfPdf(n, m, wo, wi, specProb)) : 1.0;
    float3 Le = pathEmission(hit, wi, cone);
    sum += Le * evalBSDFFull(n, m, wo, wi) *
           (fogTransmittance(origin, wi, hit.t) * cosine * weight / pdf);
#endif
  }
  return sum;
}
