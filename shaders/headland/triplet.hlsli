// Sensor-to-scene transport, millimetres, monochromatic optics at 550 nm.
// iMouse: focus in metres, f-number, blades, blade rotation in degrees.
// iTweakA: target xyz in metres and camera distance. iTweakB.x: sensor width.
static const float crownIndex=1.51848430, flintIndex=1.62609917;
bool glassSurface(inout float3 p,inout float3 d,float z,float radius,float clearRadius,float eta){
 float3 centre=float3(0,0,z+radius);
 float3 offset=p-centre;
 float b=dot(offset,d);
 float det=b*b-dot(offset,offset)+radius*radius;
 if(det<=0)return false;
 float t=-b+sign(radius)*sqrt(det);
 if(t<=0)return false;
 p+=t*d;
 if(dot(p.xy,p.xy)>clearRadius*clearRadius)return false;
 d=refract(d,normalize((centre-p)/radius),eta);
 return d.z<-.0001;
}
bool rearGroup(float2 film,float gap,float2 slope,out float3 p,out float3 d){
 p=float3(film,24+gap);
 d=normalize(float3(-slope,-1));
 if(!glassSurface(p,d,24,-30,13,1/crownIndex))return false;
 if(!glassSurface(p,d,19,60,13,crownIndex))return false;
 p+=d*((15-p.z)/d.z);
 return true;
}
bool tripletRay(float2 st,float2 pupil,out float3 origin,out float3 direction,out float illumination){
 illumination=1;
 float elevation=radians(iTweakB.w);
 float3 back=iTweakB.w>0?float3(0,cos(elevation),sin(elevation)):normalize(eye);
 float3 right=float3(1,0,0),down=cross(back,right);
 origin=iTweakA.xyz+back*iTweakA.w;direction=-back;
 float z=iMouse.x*1000;
 // ABCD matrix of the six refracting surfaces, front vertex to rear vertex.
 float gap=-(.857140504*z+21.5016214)/(-.0192013005*z+.684999606);
 float2 film=(.5-st)*abs(iTweakB.x)*float2(1,.5625);
 float halfAngle=piPT/iMouse.z;
 float apothem=52.079806*.85901054/(2*iMouse.y)*sqrt(halfAngle/tan(halfAngle));
 float sector=floor(pupil.x*iMouse.z);
 float angle=sector*2*halfAngle+radians(iMouse.w);
 float2 a=float2(cos(angle),sin(angle));
 float2 stop=apothem*sqrt(pupil.y)*(a+(2*frac(pupil.x*iMouse.z)-1)*tan(halfAngle)*float2(-a.y,a.x));
 // Negative sensor width selects the matched paraxial camera.
 if(iTweakB.x<0){
  float2 lens=stop/.85901054;
  float imageDistance=52.079806*z/(z-52.079806);
  float2 delta=-film*(z/imageDistance)-lens;
  origin+=(right*lens.x+down*lens.y)*.001;
  direction=normalize(right*delta.x+down*delta.y-back*z);
  return true;
 }
 // Reverse projection through the last element. Correct the paraxial
 // prediction at the stop, then test the actual clear apertures.
 float B=7.178941+gap*.8413621;
 float2 slope=(.8413621*film-stop)/B;
 float3 p,d;
 if(!rearGroup(film,gap,slope,p,d))return false;
 slope+=(p.xy-stop)/B;
 if(!rearGroup(film,gap,slope,p,d))return false;
 if(marineOn(32)){
  // One more correction at the actual stop for oblique bundles.
  slope+=(p.xy-stop)/B;
  if(!rearGroup(film,gap,slope,p,d))return false;
 }
 if(marineOn(64)){
  float cos2=rcp(1+dot(slope,slope));
  illumination=cos2*cos2;
 }
 float theta=atan2(p.y,p.x)-radians(iMouse.w);
 float edgeAngle=round(theta/(2*halfAngle))*(2*halfAngle)+radians(iMouse.w);
 if(dot(p.xy,p.xy)>100 || dot(p.xy,float2(cos(edgeAngle),sin(edgeAngle)))>apothem)return false;
 if(!glassSurface(p,d,12,48,11,1/flintIndex))return false;
 if(!glassSurface(p,d,10,-48,11,flintIndex))return false;
 if(!glassSurface(p,d,5,-90,14,1/crownIndex))return false;
 if(!glassSurface(p,d,0,38,14,crownIndex))return false;
 origin+=(p.x*right+p.y*down+p.z*back)*.001;
 direction=normalize(d.x*right+d.y*down+d.z*back);
 return true;
}
