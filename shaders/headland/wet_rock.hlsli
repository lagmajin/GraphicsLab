#ifndef WET_ROCK_HLSLI
#define WET_ROCK_HLSLI
// Air/water at normal incidence. Coverage and roughness are art controls.
static const float filmF0 = (.333/2.333)*(.333/2.333);
float filmFresnel(float cosine){
 float x=1-saturate(cosine);
 return filmF0+(1-filmF0)*x*x*x*x*x;
}
float filmRoughness(float coverage,float grain){
 return lerp(.48,.175,saturate(coverage))+.115*(1-saturate(grain));
}
float filmTransmission(float coverage,float nv,float nl){
 return lerp(1,(1-filmFresnel(nv))*(1-filmFresnel(nl)),saturate(coverage));
}
float rockFilm(float wet,float z,float mineral,float joints,float hollow){
 float retained=.15*joints+.22*hollow+.17*(mineral-.5);
 return smoothstep(.04,.98,max(wet,.72*saturate(1.05-z))+retained);
}
#endif
