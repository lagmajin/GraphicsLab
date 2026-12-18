#pragma once
#include <algorithm>
#include <cmath>
namespace coast {
constexpr float filmDx=.02125f, filmDt=1.f/180;
// Unit-width discharge signal only. Does not add mass to the FLIP ledger.
// Immediate overflow coexists with a slower path along the underside of a lip.
// Each stage stores m² per metre of edge and uses a 30 Hz implicit update.
struct LipTransit {
 float attached=0,pendant=0;
 float advance(float q,float shelter,float fall){
  float direct=std::clamp(.34f+.28f*q/(q+.009f)+.19f*fall-.19f*shelter,.18f,.83f);
  float ticks=1.5f+3.6f*shelter+1.4f*(1-fall);
  float a=attached+(1-direct)*q/30;
  float transfer=a/(1+ticks);
  attached=a-transfer;
  float b=pendant+transfer;
  float release=b/(1+.7f*ticks);
  pendant=b-release;
  return direct*q+30*release;
 }
};
struct PocketFlux {float take,leak;};
inline PocketFlux exchangePocket(float shelter,float sub,float contact,float& mobile,float& air,
                                 float& pool,float& trapped){
    float capacity=.013f*shelter;
    // Fill from the mobile layer. A submerged pocket stays full until exposure.
    float take=std::min(std::max(0.f,capacity-pool),contact*.46f*std::max(0.f,mobile-.002f));
    float gas=take*air/std::max(.002f,mobile);
    mobile-=take;air-=gas;pool+=take;trapped+=gas;
    float fraction=(1-sub)/(1+30*(.11f+.37f*shelter));
    float leak=pool*fraction;
    mobile+=leak;pool-=leak;
    air+=trapped*fraction;trapped*=1-fraction;
    return {take,leak};
}
inline float mobileDepth(float bed,float other,float depth){
 return std::max(0.f,depth-(std::max(bed,other)-bed));
}
// Advect entrained foam as a column inventory, with the water donor.
inline float foamTransfer(float q,float ha,float hb,float ma,float mb){
 float h=q>=0?ha:hb;
 return h>0?q*std::clamp((q>=0?ma:mb)/h,0.f,1.f):0;
}
// Both opposite faces must supply water; a single wall cannot trigger it.
inline float meetingFlux(float left,float right){
 return std::max(0.f,std::min(left,-right));
}
// A single weak-flow release per interval. Max input per frame is
// 4.54 ml, below the smallest 5 ml packet. Return time in frame units.
inline float advanceDrip(float& held,float flux,float packet,int frame){
 if(flux>=.0016f||flux<.00003f){held=0;return -100;}
 float dv=.085f*flux/30;
 held+=dv;
 if(held<packet)return -100;
 held-=packet;
 return frame-held/dv;
}
struct MicroDrop {float x,y,z,r,u,v,w;};
constexpr int microLimit=64;
// Bounded curvature of the free surface, expressed as pressure head.
// sigma/(rho*g) has units of square metres. One-sided dry neighbours
// are excluded: the solid contour is not a liquid meniscus.
inline float tensionHead(float center,float l,float r,float b,float t){
 auto slope=[&](float h){
  float dz=center-h;
  return dz/std::sqrt(filmDx*filmDx+dz*dz);
 };
 return (.072f/(1000.f*9.81f*filmDx))*(slope(l)+slope(r)+slope(b)+slope(t));
}
// Contact-line hysteresis: a weak front needs a larger head to advance
// onto a dry cell than to rewet a recently drained channel.
inline float contactResistance(float donor,float receiver,float wet,float speed){
 float edge=std::clamp(1-receiver/.0015f,0.f,1.f);
 float thin=std::clamp(1-donor/.009f,0.f,1.f);
 float slow=std::clamp(1-std::abs(speed)/.24f,0.f,1.f);
 return edge*thin*slow*(.0035f-.0025f*wet);
}
// Positive transfer goes from A to B. Both cells use this same quantity.
inline float filmTransfer(float a,float b,float ha,float hb,float& speed,
                          float fa,float fb,float va,float vb,
                          float pressure=0,float wetA=1,float wetB=1,bool capillary=false){
 float left=mobileDepth(a,b,ha),right=mobileDepth(b,a,hb);
 if(left+right<1e-6f){speed=0;return 0;}
 speed+=.5f*(fa*(va-speed)+fb*(vb-speed));
 float head=a-b+ha-hb+pressure;
 if(capillary){
  float barrier=head>0?contactResistance(ha,hb,wetB,speed):contactResistance(hb,ha,wetA,speed);
  head=std::copysign(std::max(0.f,std::abs(head)-barrier),head);
  if(barrier>0 && head==0)speed*=.35f;
 }
 float g=head/filmDx;
 float drag=.989f-.092f*.002f/(.002f+left+right);
 speed=std::clamp(drag*speed+9.81f*filmDt*g/std::sqrt(1+g*g),-.91f,.91f);
 static_assert(4*.91f*filmDt<filmDx);
 return speed*(filmDt/filmDx)*(speed>=0?left:right);
}
}
