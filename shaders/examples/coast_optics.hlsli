// S and p power reflectance for incidence from air.
float2 polarizedPower(float c){
 const float eta=1.333;
 c=saturate(c);
 float ct=sqrt(1-(1-c*c)/(eta*eta));
 float rs=(c-eta*ct)/(c+eta*ct), rp=(eta*c-ct)/(eta*c+ct);
 return float2(rs*rs,rp*rp);
}

float dielectric(float c){
 return dot(polarizedPower(c),float2(.5,.5));
}

// Rayleigh sky polarization projected onto the local s axis. Only the
// molecular sky is polarized here. Cloud, aerosol and sun remain unpolarized.
float skyQ(float3 r,float3 sun,float3 n){
 float3 e=cross(sun,r),s=cross(n,r);
 float e2=dot(e,e),s2=dot(s,s);
 float alignment=dot(e,s);
 float cos2phi=2*alignment*alignment/max(e2*s2,1e-10)-1;
 float c=dot(r,sun);
 return .63*cos2phi*e2/(1+c*c);
}

// Beckmann Smith approximation. alpha is sqrt(2) times RMS slope.
float maskG(float3 w,float2 variance){
 if(w.z<=0) return 0;
 float a=w.z*rsqrt(max(1e-9,2*dot(w.xy*w.xy,variance)));
 return a>=1.6?1:(3.535*a+2.181*a*a)/(1+2.276*a+2.577*a*a);
}

// Distant sky in reflected direction. The sun disk is integrated separately.
// Filter cloud contrast by the angular footprint of the unresolved slopes.
float3 reflectedSky(float3 r,float mu,float2 variance,float t,out float3 molecular){
 float elevation=saturate(r.z);
 float haze=exp(-4.6*elevation);
 float3 clearSky=lerp(float3(.092,.265,.57),float3(1.2,1.47,1.65),haze);
 float2 uv=r.xy/(.46+elevation)-t*float2(.003,.001);
 float blur=saturate(7*sqrt(variance.x+variance.y));
 float deck=.62*noise(uv*3.8+16)+.38*noise(uv*7.4+32);
 float cloud=smoothstep(.39-.16*blur,.68+.16*blur,deck);
 molecular=clearSky*(1-.78*cloud);
 float3 sky=lerp(clearSky,float3(2.7,2.88,2.94),.78*cloud);
 // Forward scattering by atmospheric aerosols, outside the solar disk.
 float halo=.045/(1.018-mu+3*(variance.x+variance.y));
 return sky+float3(1,.89,.71)*halo;
}

float3 seaLight(float3 body,float3 n,float3 view,float2 variance,float visible,float2 wind,
                bool ocean,float t,out float3 skyTerm,out float3 sunTerm){
 float3 l=normalize(sunVector);
 float3 tangent=normalize(float3(wind,0)-n*dot(n.xy,wind));
 float3x3 basis=float3x3(tangent,cross(n,tangent),n);
 float3 v=mul(basis,view);
 float3 reflected=reflect(-view,n);
 float mu=saturate(dot(reflected,l));
 float3 sky;
 float3 molecular;
 sky=reflectedSky(reflected,mu,variance,t,molecular);
 float3 axis=normalize(cross(l,float3(0,0,1)));
 float3 ortho=cross(l,axis);
 float glint=0;
 // Four equal-area quadrants on a solar disk of angular radius 0.266 deg.
 [unroll] for(int j=0;j<4;j++){
  float3 light=normalize(l+.00232*((j&1?1:-1)*axis+(j&2?1:-1)*ortho));
  float3 local=mul(basis,light);
  float3 h=normalize(local+v);
  float nh=max(.001,h.z);
  float2 slope=h.xy/nh;
  float exponent=-.5*dot(slope*slope,1/variance);
  // A narrow core and heavier tails. Weights sum to one, weighted
  // variance scale = .8*.65 + .2*2.4 = 1 on both axes.
  float density=ocean ? (.8/.65)*exp(exponent/.65)+(.2/2.4)*exp(exponent/2.4)
                      : exp(exponent);
  float D=density/(6.283185*sqrt(variance.x*variance.y)*nh*nh*nh*nh);
  glint+=dielectric(dot(v,h))*D*maskG(local,variance);
 }
 glint*=.25*maskG(v,variance)/max(.001,4*v.z);
 float2 power=polarizedPower(v.z);
 float F=.5*(power.x+power.y);
 float Q=skyQ(reflected,l,n);
 skyTerm=F*sky+.5*(power.x-power.y)*Q*molecular;
 sunTerm=float3(1,.94,.81)*glint*.83*visible;
 return sqrt((1-F)*body*body+skyTerm+sunTerm);
}

float3 filmLight(float3 body,float3 n,float3 view,float2 variance,float t){
 float3 skyTerm,sunTerm;
 return seaLight(body,n,view,variance,1,float2(1,0),false,t,skyTerm,sunTerm);
}

// Local forward photon gather. Each source cell sends one refracted
// bundle to a horizontal patch of seabed. Gaussian footprints overlap.
float focus(float2 target,float t,float z,float2 broad){
 if(z<.05 || z>4.)return 1;
 float3 incident=-normalize(sunVector);
 float3 meanRay=refract(incident,normalize(float3(-broad,1)),1/1.333);
 float2 source=target+meanRay.xy*z/meanRay.z;
 // Local wave packets drift shoreward.
 // Apply one translation per gather so a flat bed keeps unit gain.
 float2 drift=target-float2(.17,.43)*t;
 float2 jitter=float2(fb(drift*.92),fb(drift*1.21+31))-.5;
 float2 shift=.81*jitter;
 float gain=.23+.48*smoothstep(.27,.75,fb(.68*drift+18));
 float energy=0,reference=0;
 float spacing=.072+.023*z;
 [loop] for(int i=0;i<25;i++){
  float2 delta=float2(i%5-2,i/5-2);
  float2 at=source+delta*spacing;
  float2 phaseAt=at+shift;
  float4 k=4.2*exp2(.41*float4(0,1,2,3));
  float4 j=float4(0,1,2,3);
  float4 a=1.57+1.24*sin(4.73*j+1.1+j*j*.27);
  float4 dx=cos(a),dy=sin(a);
  float4 g=(.035-.00145*j)*cos(k*(dx*phaseAt.x+dy*phaseAt.y)-sqrt(9.81*k+.000071*k*k*k)*t+4.31*j);
  float3 ray=refract(incident,normalize(float3(-broad-float2(dot(dx,g),dot(dy,g)),1)),1/1.333);
  float2 offset=(at-ray.xy*z/ray.z-target)/spacing;
  energy+=exp(-1.05*dot(offset,offset));
  reference+=exp(-1.05*dot(delta,delta));
 }
 return lerp(1,clamp(energy/reference,.51,2.1),gain*(1-smoothstep(2,4,z)));
}

// Effective attenuation sampled at 610/535/460 and 660/565/420 nm.
// Two taps per RGB channel, normalized to unit transmission at zero path.
float3 transmittance(float path){
 return .55*exp(-float3(.68,.177,.146)*path)
       +.45*exp(-float3(1.19,.26,.224)*path);
}

// Four view-ray segments. Transmittance differences integrate each
// constant source exactly for the same two-band-per-channel extinction.
float3 volumeLight(float2 p,float3 ray,float3 beam,float path,float sunPath,
                   float3 ambient,float flux,float light,float suspended,float2 advection){
 float3 sum=0,prior=1;
 float mu=dot(beam,-ray);
 const float g=.31;
 float phase=(1-g*g)/pow(max(.01,1+g*g-2*g*mu),1.5);
 float back=phase*pow(1+g,2)/(1-g);
 [loop] for(int i=0;i<4;i++){
  float f=(i+.5)*.25;
  float2 pointUV=p+ray.xy*path*f;
  float strata=noise(pointUV*1.56+advection+float2(.56,-.84)*path*f);
  float haze=suspended*strata*f;
  float3 source=ambient*(.31+.62*flux*light*back)*(1+.27*(strata-.5));
  source=lerp(source,float3(.37,.34,.21),.34*haze);
  float3 nextT=transmittance((path+sunPath)*(.25*(i+1)));
  sum+=source*(prior-nextT);
  prior=nextT;
 }
 return sum;
}
