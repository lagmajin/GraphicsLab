// Mesh members. Sample coarse and particle grids in a common 4.25 cm
// coordinate system. Stream two z slices so there is no full fine centre grid.
 std::vector<unsigned char> detail;
 void refinedWater(const std::vector<unsigned char>& coarse,bool relax){
  constexpr int W=4*X-1,H=4*Y-1,D=4*Z-1,A=W*H;
  const int stride[]={1,W,A};
  const V axis[]={{1,0,0},{0,1,0},{0,0,1}};
  // Normalized separable tent inside the local band. An intervening
  // solid sample blocks the tap, so a roof cannot diffuse water vertically.
  const int size=8*N;
  std::vector<unsigned char> blocked(size),blur=detail,temp(size);
  for(int z=0;z<2*Z;z++)for(int y=0;y<2*Y;y++)for(int x=0;x<2*X;x++){
   int a=2*x-4,b=2*y-4,c=2*z-14;
   if(!rockSdf.empty()&&unsigned(a)<S&&unsigned(b)<SY&&unsigned(c)<SZ)
    blocked[x+2*X*y+4*P*z]=rockSdf[a+S*b+SP*c]<0;
  }
  for(int step:{1,2*X,4*P}){
   for(int j=step;j<size-step;j++){
    if(blocked[j]){temp[j]=blur[j];continue;}
    int lo=1-blocked[j-step],hi=1-blocked[j+step];
    temp[j]=(2*blur[j]+lo*blur[j-step]+hi*blur[j+step]+1)/(2+lo+hi);
   }
   blur.swap(temp);
  }
  std::vector<float> samples(2*A);
  std::vector<Vertex> ring(2*A);
  for(int z=0;z<D;z++){
   int upper=(z&1)*A;
   for(int y=0;y<H;y++)for(int x=0;x<W;x++){
    int i=x/2+2*X*(y/2)+4*P*(z/2);
    int a=x&1,b=2*X*(y&1),c=4*P*(z&1);
    float base=.125f*(coarse[i]+coarse[i+a]+coarse[i+b]+coarse[i+a+b]+
                      coarse[i+c]+coarse[i+a+c]+coarse[i+b+c]+coarse[i+a+b+c]);
    int u=x-162,v=y-122,w=z-52;
    int border=std::min({u,v,w,2*X-1-u,2*Y-1-v,2*Z-1-w});
    if(border>7){
     int k=u+2*X*v+4*P*w;
     // Retain airborne clusters absent from the bulk, but do not let the
     // old height proxy fill the void on the underside of a shelf.
     float rho=.14f*detail[k]+.86f*blur[k];
     if(!falling.empty()){
      int j=u/2+X*(v/2)+P*(w/2);
      int l=u&1,m=X*(v&1),n=P*(w&1);
      float r=.125f*(falling[j]+falling[j+l]+falling[j+m]+falling[j+l+m]+
                     falling[j+n]+falling[j+l+n]+falling[j+m+n]+falling[j+l+m+n]);
      rho=std::max(rho,std::min(255.f,113*r+std::min(60.f,rho)*std::min(1.f,2*r)));
     }
     float t=std::min(1.f,(border-7)*.08333333f);
     base+=t*t*(3-2*t)*(rho-base);
    }
    samples[upper+x+y*W]=base;
   }
   if(!z)continue;
   int lower=A-upper;
   for(int y=0;y<H-1;y++)for(int x=0;x<W-1;x++){
    int j=x+y*W;
    float d[8];int mask=0;
    for(int k=0;k<8;k++){
     d[k]=samples[(k<4?lower:upper)+j+(k&1)+W*((k>>1)&1)]-102.5f;
     if(d[k]>0)mask|=1<<k;
    }
    if(mask==0||mask==255)continue;
    V p={},n={};int num=0;
    for(int a=0;a<3;a++)for(int k=0;k<8;k++){
     if(k&(1<<a))continue;
     float f=d[k],g=d[k+(1<<a)];
     n=n+axis[a]*(f-g);
     if((f>0)==(g>0))continue;
     p=p+V{float(k&1),float((k>>1)&1),float(k>>2)}+axis[a]*(f/(f-g));
     num++;
    }
    p=p*(1.f/num);
    // Bias away from collapsed corners without smoothing across air gaps.
    if(relax)p=p*.90f+V{.05f,.05f,.05f};
    int index=j+lower;
    if(n.x*n.x+n.y*n.y+n.z*n.z<1.e-8f)n={0,0,1};
    ring[index]={(V{x-324.f,y-244.f,z-80.f}+p)*.0425f,n,1};
    for(int a=0;a<3;a++){
     if((d[0]>0)==(d[1<<a]>0))continue;
     if((a!=0&&!x)||(a!=1&&!y)||(a!=2&&z==1))continue;
     int b=stride[(a+1)%3],c=stride[(a+2)%3];
     if(d[0]<0)std::swap(b,c);
     auto at=[&](int offset){return ring[(index+2*A-offset)%(2*A)];};
     quad(at(0),at(b),at(b+c),at(c));
    }
   }
  }
 }
