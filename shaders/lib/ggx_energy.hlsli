#include "ggx_energy_table.hlsli"

float4 ggxEnergy(float rough, float mu) {
  float2 uv = float2(sqrt(saturate(mu)),saturate(rough))*32;
  uint2 k = min(uint2(uv),31u);
  float2 w = uv-k;
  uint i = k.y*33+k.x;
  return lerp(lerp(ggxEnergyTable[i],ggxEnergyTable[i+1],w.x),
              lerp(ggxEnergyTable[i+33],ggxEnergyTable[i+34],w.x),w.y);
}

float smithOverCos(float mu, float rough) {
  float alpha = max(rough*rough,1e-4);
  return 2/(mu+sqrt(alpha*alpha+(1-alpha*alpha)*mu*mu));
}

float dielectric15(float vh) {
  float ct = sqrt(1-(1-vh*vh)/2.25);
  float2 a = float2(vh,1.5*vh), b = float2(1.5*ct,ct);
  float2 r = (a-b)/(a+b);
  return .5*dot(r,r);
}

float3 scatterGain(float3 favg, float avg) {
  return favg*favg*avg/max(1-favg*(1-avg),1e-6);
}

// Reciprocal diffuse substrate and separable multiple scattering.
// Mix complete dielectric and conductor BRDFs for fractional metalness.
float3 energyBase(Mat m, float noV, float noL, float vh, float D) {
  float4 v=ggxEnergy(m.rough,noV), l=ggxEnergy(m.rough,noL);
  float3 color=saturate(m.albedo);
  float3 F=lerp(dielectric15(vh).xxx,F_Schlick(color,vh),m.metal);
  float3 spec=F*(.25*D*smithOverCos(noV,m.rough)*smithOverCos(noL,m.rough));
  // Store average loss directly to avoid cancellation near a mirror.
  float avgE=1-v.z;
  float gain=0;
#ifdef GGX_MULTI
  // Cosine mean of exact unpolarized Fresnel at relative IOR 1.5.
  gain=scatterGain(.091778.xxx,avgE).x;
  float3 metalGain=scatterGain(color+(1-color)/21,avgE);
  float missing=(1-v.x)*(1-l.x)/max(v.z,1e-10);
  spec+=lerp(gain.xxx,metalGain,m.metal)*(missing/PI_F);
#endif
  float tv=1-v.y-gain*(1-v.x);
  float tl=1-l.y-gain*(1-l.x);
  float avg=1-v.w-gain*v.z;
  return spec + color*(1-m.metal)*(tv*tl/(PI_F*max(avg,1e-6)));
}
