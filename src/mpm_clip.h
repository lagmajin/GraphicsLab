#pragma once
#include "sand_frame.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <istream>
#include <string>

// Little-endian cache written by tools/mpm/bake.py. Stable index = material ID.
class MpmClip {
  struct Point { float x, y, vx, vy; };
  static_assert(sizeof(Point) == 16);
  std::vector<std::vector<Point>> frames;
  std::vector<uint32_t> spawn;
public:
  static constexpr int duration = 720;
  bool load(std::istream& in) {
    char magic[4];
    if (!in.read(magic, 4) || std::string(magic, 4) != "MPM1") return false;
    std::vector<std::vector<Point>> data(duration + 1);
    for (int i = 1; i <= duration; ++i) {
      uint32_t n;
      if (!in.read(reinterpret_cast<char*>(&n), 4) || n > 10000 ||
          n < data[i-1].size() || (i > 350 && n != data[i-1].size())) return false;
      data[i].resize(n);
      if (!in.read(reinterpret_cast<char*>(data[i].data()), n*sizeof(Point))) return false;
      for (auto& p : data[i]) {
        if (!(p.x >= 2 && p.x <= 237 && p.y >= 3 && p.y <= 109 &&
              std::abs(p.vx) <= 3 && std::abs(p.vy) <= 3)) return false;
        p.x = 490 + 1.25f*p.x;
        p.y = 32.25f + 1.25f*p.y;
        p.vx *= 1.25f;
        p.vy *= 1.25f;
      }
    }
    if (data.back().empty() || in.peek() != EOF) return false;
    spawn.clear();
    for (const auto& frame : data)
      while (spawn.size() < frame.size()) {
        const auto& p = frame[spawn.size()];
        spawn.push_back(SandSim::packAdv(int(p.x), int(p.y)));
      }
    frames.swap(data);
    return true;
  }

  void build(int tick, SandSim& bed, SandFrame& frame) const {
    const auto& points = frames[std::clamp(tick, 0, duration)];
    // A conservative height proxy for shadows only. The particles themselves
    // never get snapped to this grid, including multiple points in one cell.
    constexpr int floorY = SandSim::studioFloor;
    std::array<int, SandSim::W> top{};
    top.fill(floorY-1);
    for (auto p : points) {
      if (p.vy < -0.65f || p.vy > 0.65f) continue;
      for (int x = int(p.x)-1; x <= int(p.x)+1; ++x)
        top[x] = std::max(top[x], int(p.y));
    }
    for (int x = 480; x < 800; ++x) {
      int h = std::min(top[x], std::max(top[x-2], top[x+2])+1);
      for (int y = floorY; y < 186; ++y) {
        int i = y*SandSim::W+x;
        bed.cells[i] = y <= h ? SandSim::make(1, uint32_t(i)&65535u) : 0;
        bed.rposX[i] = x+0.5f;
        bed.rposY[i] = y+0.5f;
      }
    }
    frame.build(bed);
    auto& out = frame.instances;
    out.clear();
    // Velocity byte 254 selects the MPM layout. Use 1/64-cell positions
    // and actual velocity in 1/1024-cell units for the shutter.
    for (size_t i = 0; i < points.size(); ++i) {
      auto p = points[i];
      uint32_t seed = uint32_t(i*40503+71) & 65535u;
      uint32_t occ = uint32_t(std::clamp((top[int(p.x)]+1-p.y)*80,0.f,252.f));
      out.push_back(SandSim::packAdv(int(p.x*64+0.5f), int(p.y*64+0.5f)));
      out.push_back(seed | (254u << 16) | (occ << 24));
      out.push_back(spawn[i]);
      out.push_back(SandSim::packAdv(int(p.vx*1024), int(p.vy*1024)));
    }
  }
};
