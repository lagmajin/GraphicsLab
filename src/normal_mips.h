#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>

// Generic material atlas only. Level zero retains its three RGBA layers.
// Higher levels store normal statistics in their top rows, never mixing
// albedo/roughness into the normal filter. Padding obeys D3D12 upload rules.
namespace normal_mips {
struct Mean {
  float x=0, y=0, z=0;
  float length2() const { return x*x+y*y+z*z; }
  Mean scaled(float s) const { return {x*s,y*s,z*s}; }
  void add(Mean n, float w) { x+=n.x*w; y+=n.y*w; z+=n.z*w; }
};

inline Mean decode(const uint8_t* p) {
  Mean n{2.f*p[0]-255,2.f*p[1]-255,std::max(12.75f,2.f*p[2]-255)};
  return n.scaled(1/std::sqrt(n.length2()));
}

inline void encode(uint8_t* out, Mean m) {
  // For a distribution of unit vectors, E[|n-E[n]|^2] = 1-|E[n]|^2.
  // Keep RMS separately: inferring it from quantized RGB loses smooth detail.
  float r2 = m.length2();
  Mean n = m.scaled(1/std::sqrt(std::max(r2,1e-12f)));
  auto unorm = [](float x) { return uint8_t(std::clamp(x,0.f,1.f)*255+0.5f); };
  out[0] = unorm(.5f+.5f*n.x);
  out[1] = unorm(.5f+.5f*n.y);
  out[2] = unorm(.5f+.5f*n.z);
  out[3] = unorm(std::sqrt(std::max(0.f,1-r2)));
}

inline bool pack(std::vector<uint8_t>& data, int width, int height, bool moments,
                 std::vector<uint32_t>& offsets, std::vector<uint32_t>& pitches) {
  if (width<1 || height<1 || width>16384 || height>16384 ||
      (moments && height%3) || data.size()!=size_t(width)*height*4) return false;
  offsets.clear();
  pitches.clear();
  int w=width, h=height/3;
  size_t bytes=0;
  for (int level=0;;++level) {
    uint32_t pitch=(4*w+255)&~255u;
    bytes=(bytes+511)&~size_t(511);
    offsets.push_back(uint32_t(bytes));
    pitches.push_back(pitch);
    bytes+=size_t(pitch)*std::max(1,height>>level);
    if (!moments || (w==1 && h==1)) break;
    w=std::max(1,w/2);
    h=std::max(1,h/2);
  }
  // Reuse the base upload allocation. Move rows backwards for odd widths.
  data.resize(bytes);
  if (pitches[0]!=4*width) {
    for (int y=height-1;y>0;--y)
      std::memmove(data.data()+size_t(y)*pitches[0],data.data()+size_t(y)*width*4,width*4);
  }
  w=width;
  h=height/3;
  std::vector<Mean> prev;
  for (size_t level=1;level<offsets.size();++level) {
    int nw=std::max(1,w/2), nh=std::max(1,h/2);
    std::vector<Mean> next(size_t(nw)*nh);
    auto read = [&](int x,int y) {
      return level==1 ? decode(data.data()+size_t(y+h)*pitches[0]+4*x) : prev[y*w+x];
    };
    for (int y=0;y<nh;++y) for (int x=0;x<nw;++x) {
      Mean m;
      // Integer overlap lengths handle odd dimensions without losing the
      // last row or column. Never feed the UNORM preview back into the means.
      int left=x*w, top=y*h;
      for (int j=top/nh;j*nh<top+h;++j) {
        int dy=std::min(top+h,(j+1)*nh)-std::max(top,j*nh);
        for (int i=left/nw;i*nw<left+w;++i) {
          int dx=std::min(left+w,(i+1)*nw)-std::max(left,i*nw);
          m.add(read(i,j),float(dx*dy));
        }
      }
      m=m.scaled(1.f/(w*h));
      next[y*nw+x]=m;
      encode(data.data()+offsets[level]+y*pitches[level]+4*x,m);
    }
    prev.swap(next);
    w=nw;
    h=nh;
  }
  return true;
}
} // namespace normal_mips
