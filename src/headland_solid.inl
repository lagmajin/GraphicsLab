// Mesh member functions. Same signed samples as the two MAC masks and CCD.
 static constexpr int SY=481,SP=S*SY,SZ=113;
 std::vector<signed char> rockSdf;
 void readRock(const std::string& file){
  std::ifstream f(file,std::ios::binary);
  if(!f)return;
  char tag[8];
  rockSdf.resize(SP*SZ);
  if(!f.read(tag,8)||std::string(tag,8)!="SDF641v1"||
     !f.read((char*)rockSdf.data(),rockSdf.size())||f.peek()!=EOF)
   throw std::runtime_error("invalid shelf SDF");
 }
 // Two slices of dual vertices suffice. The last edge in each quad is
 // reached only after the other three incident cells have been visited.
 void solidSurface(){
  std::vector<Vertex> ring(2*SP);
  constexpr float h=.02125f;
  const int step[]={1,S,SP};
  const V axis[]={{1,0,0},{0,1,0},{0,0,1}};
  for(int z=-1;z<SZ;z++)for(int y=0;y<SY;y++)for(int x=0;x<S;x++){
   int index=x+y*S+((z+1)&1)*SP;
   int edge=std::min({x,y,S-1-x,SY-1-y});
   float d[8];int mask=0;
   for(int k=0;k<8;k++){
    int j=std::min(S-1,x+(k&1))+S*std::min(SY-1,y+((k>>1)&1));
    int level=z+(k>>2);
    d[k]=level<0?-128.f:(level>=SZ?128.f:float(rockSdf[j+level*SP]));
    if(d[k]<0)mask|=1<<k;
   }
   if(!mask||mask==255)continue;
   V p={},n={};int crossings=0;
   for(int a=0;a<3;a++)for(int k=0;k<8;k++){
    if(k&(1<<a))continue;
    float f=d[k],g=d[k+(1<<a)];
    n=n+axis[a]*(g-f);
    if((f<0)==(g<0))continue;
    p=p+V{float(k&1),float((k>>1)&1),float(k>>2)}+axis[a]*(f/(f-g));
    crossings++;
   }
   p=p*(1.f/crossings);
   V point={(x+p.x-320)*h,(y+p.y-240)*h,(z+p.z-40)*h};
   // Outside the collision band's vertical or horizontal extent, meet the
   // terrain fans at exactly their original vertices.
   int j=x+y*S;
   if(edge==0){
    point={(x-320)*h,(y-240)*h,relief[j]};
    n={relief[std::max(0,x-1)+y*S]-relief[std::min(S-1,x+1)+y*S],
       relief[x+std::max(0,y-1)*S]-relief[x+std::min(SY-1,y+1)*S],2*h};
   }else if(z<0||z==SZ-1){
    float outside=.25f*(relief[j]+relief[j+1]+relief[j+S]+relief[j+S+1]);
    point.z=z<0?std::min(-40*h,outside):std::max((SZ-41)*h,outside);
   }
   if(edge>2&&z>=0&&z<SZ-1){
    // Project the dual point towards the collision zero set. Keep it in
    // its own cell; crossing a face would fold adjacent polygons.
    for(int it=0;it<3;it++){
     float value=0;V grad={};
     for(int k=0;k<8;k++){
      float a=k&1?p.x:1-p.x,b=k&2?p.y:1-p.y,c=k&4?p.z:1-p.z;
      value+=a*b*c*d[k];
      grad.x+=(k&1?1:-1)*b*c*d[k];
      grad.y+=(k&2?1:-1)*a*c*d[k];
      grad.z+=(k&4?1:-1)*a*b*d[k];
     }
     float sq=grad.x*grad.x+grad.y*grad.y+grad.z*grad.z;
     if(sq<1.e-6f||std::abs(value)<.1f)break;
     p=p-grad*(value/sq);
     p.x=std::clamp(p.x,.025f,.975f);p.y=std::clamp(p.y,.025f,.975f);p.z=std::clamp(p.z,.025f,.975f);
    }
    // A saddle may have a vanishing gradient. Bracket the zero against
    // the nearest opposite-sign corner without leaving the dual cell.
    auto valueAt=[&](V q){
     float v=0;
     for(int k=0;k<8;k++)v+=d[k]*(k&1?q.x:1-q.x)*(k&2?q.y:1-q.y)*(k&4?q.z:1-q.z);
     return v;
    };
    float value=valueAt(p);
    if(std::abs(value)>.15f){
     V target={};float best=4;
     for(int k=0;k<8;k++)if((d[k]<0)!=(value<0)){
      V q={float(k&1),float((k>>1)&1),float(k>>2)},e=p-q;
      float dist=e.x*e.x+e.y*e.y+e.z*e.z;
      if(dist<best){best=dist;target=q;}
     }
     for(int it=0;it<10;it++){
      V mid=(p+target)*.5f;
      if((valueAt(mid)<0)==(value<0))p=mid;else target=mid;
     }
    }
    point={(x+p.x-320)*h,(y+p.y-240)*h,(z+p.z-40)*h};
   }
   if(n.x*n.x+n.y*n.y+n.z*n.z<1.e-9f)n={0,0,1};
   ring[index]={point,n,0};
   for(int a=0;a<3;a++){
    if((d[0]<0)==(d[1<<a]<0))continue;
    if((a!=0&&!x)||(a!=1&&!y)||(a!=2&&z<0))continue;
    int b=step[(a+1)%3],c=step[(a+2)%3];
    if(d[0]>0)std::swap(b,c);
    auto at=[&](int offset){return ring[(index+2*SP-offset)%(2*SP)];};
    quad(at(0),at(b),at(b+c),at(c));
   }
  }
 }
