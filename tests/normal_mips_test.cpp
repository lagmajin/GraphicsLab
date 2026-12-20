#include "normal_mips.h"
#include <cstdio>
#include <cstdlib>

#define CHECK(cond) do { if (!(cond)) { std::fprintf(stderr,"check failed on line %d\n",__LINE__); std::exit(1); } } while (0)

void exercise(int w, int h, bool flat) {
  std::vector<uint8_t> image(size_t(w)*h*12,42);
  normal_mips::Mean sum;
  for (int i=0;i<w*h;i++) {
    auto* p=image.data()+4*(w*h+i);
    p[0]=flat ? 128 : (i%2 ? 204 : 51);
    p[1]=128;
    p[2]=230;
    sum.add(normal_mips::decode(p),1);
  }
  auto raw=image;
  std::vector<uint32_t> offsets,pitches;
  CHECK(normal_mips::pack(image,w,3*h,true,offsets,pitches));
  for (int i=0;i<3*h;++i)
    CHECK(std::memcmp(image.data()+i*pitches[0],raw.data()+4*w*i,4*w)==0);
  for (size_t i=0;i<offsets.size();i++) {
    CHECK(offsets[i]%512==0 && pitches[i]%256==0);
    CHECK(pitches[i]>=4*std::max(1,w>>i));
    size_t end=offsets[i]+pitches[i]*std::max(1,(3*h)>>i);
    CHECK(end<=(i+1<offsets.size()?offsets[i+1]:image.size()));
    if (flat && i) CHECK(image[offsets[i]+3]==0);
  }
  if (w*h==1) { CHECK(offsets.size()==1); return; }
  uint8_t expected[4];
  normal_mips::encode(expected,sum.scaled(1.f/(w*h)));
  const auto* last=image.data()+offsets.back();
  for (int c=0;c<4;++c) CHECK(std::abs(int(expected[c])-last[c])<=1);
  if (!flat && (w*h)%2==0) CHECK(std::abs(int(last[3])-153)<=2);
}

int main() {
  for (int w:{1,2,5,64,129,255}) for (int h:{1,2,7,64,129}) {
    exercise(w,h,true);
    exercise(w,h,false);
  }
  std::vector<uint8_t> bytes(20,255);
  std::vector<uint32_t> a,b;
  CHECK(!normal_mips::pack(bytes,1,5,true,a,b));
  CHECK(!normal_mips::pack(bytes,3,6,true,a,b));
  CHECK(normal_mips::pack(bytes,1,5,false,a,b));
  CHECK(a.size()==1 && b[0]==256);
  std::puts("normal mip tests passed");
}
