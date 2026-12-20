// PSPhoton owns the cleared linear-output plane until the backend's UAV barrier.
// Float CAS avoids choosing a fixed exposure scale for bright HDR sources.
void fgDeposit(uint address,int channel,float value) {
  if (value==0 || !isfinite(value)) return;
  [unroll] for(int k=0;k<4;k++) {
    if (k!=channel) continue;
    uint prior=0, actual;
    // A helper lane outside the raster may not receive an atomic result.
    // Bound retries even when the device returns an undefined prior value.
    [loop] for (uint attempt=0;attempt<1024;attempt++) {
      InterlockedCompareExchange(g_photonGrid[address][k],prior,asuint(asfloat(prior)+value),actual);
      if (actual==prior) break;
      prior=actual;
    }
  }
}

#ifdef FG_PAIR_SCALE
#include "ghost_motion.hlsli"
#endif
void fgTrace(uint index,int sampleId) {
  uint frame=uint(round(iTime.x/max(-iTime.w,1e-8)));
  uint seed=hash(index+hash(uint(sampleId)+hash(frame^RESEARCH_SEED))^0x4a1679cbu);
  float time=exposureTime(sampleId,FORWARD_GHOST_RAYS,seed);
#ifdef CAMERA_SHUTTER
  SlCamera c=sceneCameraAt(time-frameTime());
#else
  SlCamera c=makeSceneCamera();
#endif
  float3 fwd,right,up;
  slCameraBasis(c,fwd,right,up);
  float radius=1000*slApertureRadius(c);
  float gap=slSensorGap(c.focusDistance);
  float pitch=c.sensorHeightMm/iResolution.y;
  // Integrate irradiance on a front tangent plane, in square millimetres.
  float bound=20;
#ifdef FG_EXPLORE
  // Interleave 256 equal-area pupil strata and 256 CDF intervals.
  // All paths in a small raster block share the same stratum.
  uint width=uint(iResolution.x);
  uint block=(index/width/4)*((width+7)/8)+(index%width)/8;
  uint scramble=hash(frame^hash(uint(sampleId))^RESEARCH_SEED);
  uint key=(block*40503u+scramble)&65535u;
  uint bin=key&255u;
  uint2 square=uint2(bin&15u,bin>>4);
  float2 aperture=bound*slSampleDisk((float2(square)+random2(seed))/16);
  uint pairId=slGhostPairIndex(min(.99999994,((key>>8)+uniform01(seed))/256));
  uint slot=pairId*8+bin/32,bit=1u<<(bin&31);
  float correction=1;
#if FG_EXPLORE < 4
  if (iTime.z>=1 && !(g_photonGrid[fgPupilHistory()+slot].x&bit)) {
    if ((hash(block^hash(scramble+0x1752u))&3u)>=FG_EXPLORE) return;
    correction=4.0/FG_EXPLORE;
  }
#endif
#else
  float2 aperture=bound*slSampleDisk(random2(seed));
#endif
  float3 ro=c.position+.001*(right*aperture.x+up*aperture.y);
  // Disjoint emitter classes. Rejecting an occluded draw must not resample
  // another class: that would condition the estimator on visibility.
  int classes=0;
#ifdef HAS_MESH_LIGHTS
  classes++;
#endif
#ifdef ENV_WIDTH
  classes++;
#endif
#ifdef FG_SPHERES
  classes++;
#endif
  int family=min(classes-1,int(uniform01(seed)*classes));
  float3 ray=0, light=0;
  float inversePdf=0;
  int target=-1;
#ifdef HAS_MESH_LIGHTS
  if (family==0) {
    Hit src=meshProposal(hash(seed^0x756ef3u));
    if (src.object<0) return;
    float3 delta=src.p-ro;
    float distance=length(delta);
    if (distance<=MESH_RAY_EPS) return;
    ray=delta/distance;
    float pdf=meshLightPdf(src.object-GEN_OBJECT_COUNT,ray,distance,src.bary);
    if (!(pdf>0)) return;
    inversePdf=rcp(pdf);
    target=src.object;
  } else
#endif
#ifdef ENV_WIDTH
  if (family==classes-1) {
    float4 cell;
    ray=mapProposal(seed,cell);
    if (!(cell.w>0)) return;
    inversePdf=rcp(cell.w);
    light=cell.rgb;
  } else
#endif
  {
#ifdef FG_SPHERES
    int id=-1;
    float total=0,selected=0;
    [loop] for(int i=0;i<GEN_OBJECT_COUNT;i++) {
      GenObject obj=slObjectAt(i,time);
      if (obj.type!=0) continue;
      GenMaterial mat=g_materials[obj.material];
      float3 delta=obj.center-ro;
      float d2=dot(delta,delta);
      float w=mat.emissionStrength*dot(mat.emission,float3(.2126,.7152,.0722))
              *obj.radius*obj.radius/max(d2,1e-12);
      if (w<=0 || d2<=obj.radius*obj.radius || dot(delta,fwd)<=-obj.radius) continue;
      total+=w;
      if (uniform01(seed)*total<w) { id=i; selected=w; }
    }
    if (id<0) return;
    GenObject src=slObjectAt(id,time);
    float3 v=src.center-ro;
    float x=saturate(src.radius*src.radius/dot(v,v));
    // Stable 1-cos(thetaMax) even for a subpixel source.
    float span=x/(1+sqrt(1-x));
    float3 axis=normalize(v);
    float3 t=normalize(cross(abs(axis.y)<.99 ? float3(0,1,0) : float3(1,0,0),axis));
    float2 xi=random2(seed);
    float a=xi.x*span, phi=2*PI_F*xi.y;
    ray=normalize(axis*(1-a)+sqrt(a*(2-a))*(cos(phi)*t+sin(phi)*cross(axis,t)));
    target=id;
    inversePdf=2*PI_F*span*(total/selected);
#else
    return;
#endif
  }
  float cosFront=dot(ray,fwd);
  if (cosFront<=0) return;
  // Mesh emitters require closest-hit traversal, including the emitting triangle.
  Hit h=traceTarget(ro,ray,time,false,target>=GEN_OBJECT_COUNT ? -1 : target);
  if (h.object!=target) return;
  if (target>=0) {
    light=emitted(h.material,h.uv);
    SlAtmosphere atmo=makeSceneAtmosphere();
    atmo.steps=12;
    float3 trans;
    slAtmosphereAerial(atmo,ro,ray,normalize(g_environment.sunDirection),h.t,trans);
    light*=trans;
  }
#ifndef FG_EXPLORE
  uint pairId=slGhostPairIndex(uniform01(seed));
#endif
  float4 choice=photoPair[pairId];
#ifdef FG_SEPARATE_SOURCES
  // Rank spheres in scene order, independent of visibility and draw order.
  uint groupId=0;
#ifdef FG_SPHERES
  [loop] for (int j=0;j<GEN_OBJECT_COUNT;j++) {
    if (j==target) break;
    GenObject candidate=g_objects[j];
    if (candidate.type==0 && g_materials[candidate.material].emissionStrength>0) groupId++;
  }
#endif
#ifdef HAS_MESH_LIGHTS
  if (target>=GEN_OBJECT_COUNT) groupId+=fgMeshSlot[h.material];
  if (target<0) groupId+=FG_MESH_GROUPS;
#endif
  pairId+=groupId*PHOTO_PAIRS;
#endif
  float4 route=float4(choice.yx,choice.w,0);
  float3 incoming=-float3(dot(ray,right),dot(ray,up),cosFront);
  float zoom=(gap+PHOTO_EP)/(PHOTO_EXIT*radius);
  float scale=bound*bound*zoom*zoom*inversePdf*cosFront*classes
            /(pitch*pitch*iResolution.x*iResolution.y*FORWARD_GHOST_RAYS);
#ifdef FG_PAIR_SCALE
#ifdef CAMERA_SHUTTER
  SlCamera prev=sceneCameraAt(time-frameTime()+iTime.w);
#else
  SlCamera prev=makePrevCamera();
#endif
#ifdef FG_EXPLORE
  scale*=correction;
  bool recorded=false;
#endif
  float3 prevIncoming=0;
  bool visible=false;
  if (iTime.z>=1) visible=fgPreviousRay(prev,aperture,ray,h,time,prevIncoming);
#endif
  [loop] for(int channel=0;channel<3;channel++) {
#ifdef FG_PAIR_SCALE
    float weight=scale;
    float2 pixel,previous=0;
    if (!fgProject(c,aperture,incoming,channel,route,weight,pixel)) continue;
#ifdef FG_EXPLORE
    if (!recorded && light[channel]>0) {
      InterlockedOr(g_photonGrid[fgPupilScratch()+slot].w,bit);
      recorded=true;
    }
#endif
    float ignored=1;
    bool valid=false;
    if (visible) valid=fgProject(prev,aperture,prevIncoming,channel,route,ignored,previous);
    fgRecordPair(pairId,channel,pixel,weight*light[channel],valid,previous);
#else
    float3 o=float3(aperture,PHOTO_FRONT);
    float3 d=incoming;
    float weight=scale;
    if (!slWalkLens(o,d,radius,channel,route,-1,weight)) continue;
    float2 ep=o.xy+(PHOTO_EP-o.z)*d.xy/d.z;
    float exitLimit=2*PHOTO_EXIT*radius;
    if (dot(ep,ep)>exitLimit*exitLimit) continue;
    float2 sensor=o.xy+(-gap-o.z)*d.xy/d.z;
    float2 pixel=.5*iResolution.xy+sensor*float2(-1,1)/pitch;
    if (any(pixel<0) || any(pixel>=iResolution.xy)) continue;
    uint address=uint(pixel.y)*uint(iResolution.x)+uint(pixel.x);
#ifndef FG_RADIUS
    address+=UW_OFFSET+UW_GRID_X*UW_GRID_Y*UW_GRID_Z;
#endif
    fgDeposit(address,channel,weight*light[channel]);
#endif
  }
}

void fgPass(uint2 pixel) {
  if (any(pixel>=uint2(iResolution.xy))) return;
  uint idx=pixel.y*uint(iResolution.x)+pixel.x;
  [loop] for(int s=0;s<FORWARD_GHOST_RAYS;s++) fgTrace(idx,s);
}

#ifdef FG_RADIUS
// Only the ghost plane is filtered. Mirror around pixel boundaries so the
// symmetric kernel preserves total energy even at the edges of the sensor.
float3 fgFiltered(int2 p) {
  int2 size=int2(iResolution.xy);
  float3 sum=0;
  float norm=0;
  [loop] for(int y=-FG_RADIUS;y<=FG_RADIUS;y++) {
    [loop] for(int x=-FG_RADIUS;x<=FG_RADIUS;x++) {
      int2 q=p+int2(x,y);
      q=min(max(q,-1-q),2*size-1-max(q,-1-q));
      q=clamp(q,0,size-1);
      float w=(FG_RADIUS+1-abs(x))*(FG_RADIUS+1-abs(y));
      sum+=w*asfloat(g_photonGrid[q.y*size.x+q.x].xyz);
      norm+=w;
    }
  }
  return sum/norm;
}
#endif

#ifdef FG_HISTORY
// Each invocation owns one sensor pixel. Scene motion vectors describe
// the primary image, not the multiply reflected image inside the lens.
float3 fgAccumulate(uint index,float3 current,SlCamera cam,SlCamera prev) {
  uint pixels=uint(iResolution.x)*uint(iResolution.y);
  uint addr=UW_OFFSET+UW_GRID_X*UW_GRID_Y*UW_GRID_Z+uint(iTweakB.w)*pixels+index;
  float count=1;
  if (iTime.z>=1) {
    float4 old=asfloat(g_photonGrid[addr]);
    float3 f,r,u,pf,pr,pu;
    slCameraBasis(cam,f,r,u);
    slCameraBasis(prev,pf,pr,pu);
    float scale=cam.focalLengthMm*iResolution.y/cam.sensorHeightMm;
    float motion=scale*(length(f-pf)+length(r-pr)*.25+
        length(cam.position-prev.position)/max(.1,cam.focusDistance));
    motion+=iResolution.x*abs(cam.focalLengthMm/prev.focalLengthMm-1);
    motion+=scale*slApertureRadius(cam)*abs(rcp(cam.focusDistance)-rcp(prev.focusDistance));
    // Shorten the window as the optical configuration changes. A displacement
    // of two pixels disables history, including at abrupt focus changes.
    float confidence=saturate(1-.5*motion);
    if (motion>.01) {
      float delta=length(old.rgb-current)/max(.001,length(old.rgb)+length(current));
      confidence*=1-smoothstep(.35,.95,delta);
    }
    if (confidence>0 && old.a>=1 && all(isfinite(old))) {
      count+=min(old.a,float(FG_HISTORY-1))*confidence*confidence;
      current=lerp(old.rgb,current,rcp(count));
    }
  }
  g_photonGrid[addr]=asuint(float4(current,count));
  return current;
}
#endif
