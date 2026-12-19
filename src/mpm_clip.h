#pragma once
#include "sand_frame.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <istream>
#include <string>
#include <utility>

// Little-endian cache written by tools/mpm/bake.py. Stable index = material ID.
class MpmClip {
  struct Point { float x, y, vx, vy; };
  static_assert(sizeof(Point) == 16);
  std::vector<std::vector<Point>> frames;
  std::vector<uint32_t> spawn;
  struct Detail {
    std::vector<SandSim::Ejecta> grains;
    std::vector<std::pair<int,float>> dust;
  };
  std::vector<Detail> details;
  float cohesion = 0, radius = 0;
  bool column = false;
  bool snowModel = false;
public:
  float playbackMode() const { return column ? 0.5f : 1.f + radius; }
  float moisture() const { return snowModel ? 0.f : std::min(1.f, cohesion / 0.18f); }
  bool snow() const { return snowModel; }
  static constexpr int duration = 720;
  bool load(std::istream& in) {
    char magic[4];
    if (!in.read(magic, 4)) return false;
    float newRadius = 0, newCohesion = 0;
    uint32_t scene = 0;
    bool newSnow = false;
    if (std::string(magic, 4) == "MPM3") {
      // scene, model, then friction, cohesion, floor, gravity, radius,
      // mu, lambda, compression limit, tension limit.
      uint32_t model = 0;
      float params[9];
      if (!in.read(reinterpret_cast<char*>(&scene), 4) ||
          !in.read(reinterpret_cast<char*>(&model), 4) ||
          !in.read(reinterpret_cast<char*>(params), sizeof(params))) return false;
      bool shared = scene < 4 && model < 2 &&
            params[2] >= 0 && params[2] <= 1.2f &&
            params[3] >= 0.008f && params[3] <= 0.03f &&
            (scene == 2 ? params[4] >= 12 && params[4] <= 36 : params[4] == 0);
      if (!shared) return false;
      if (model == 0) {
        if (!(params[0] >= 0.2f && params[0] <= 0.9f &&
              params[1] >= 0 && params[1] <= 0.6f &&
              params[5] == 0 && params[6] == 0 && params[7] == 0 && params[8] == 0)) return false;
      } else {
        if (!(params[0] == 0 && params[1] == 0 &&
              params[5] >= 2 && params[5] <= 40 && params[6] >= 4 && params[6] <= 80 &&
              params[7] >= 0.005f && params[7] <= 0.08f &&
              params[8] >= 0.002f && params[8] <= 0.03f)) return false;
        newSnow = true;
      }
      newRadius = params[4]*1.25f;
      newCohesion = params[1];
    } else if (std::string(magic, 4) == "MPM2") {
      float params[5]; // friction, cohesion, floor friction, gravity, radius
      if (!in.read(reinterpret_cast<char*>(&scene), 4) ||
          !in.read(reinterpret_cast<char*>(params), sizeof(params))) return false;
      if (!(scene < 4 && params[0] >= 0.2f && params[0] <= 0.9f &&
            params[1] >= 0 && params[1] <= 0.6f && params[2] >= 0 && params[2] <= 1.2f &&
            params[3] >= 0.008f && params[3] <= 0.03f &&
            (scene == 2 ? params[4] >= 12 && params[4] <= 36 : params[4] == 0))) return false;
      newRadius = params[4]*1.25f;
      newCohesion = params[1];
    } else if (std::string(magic, 4) != "MPM1") return false;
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
    column = scene == 1;
    radius = newRadius;
    cohesion = newCohesion;
    snowModel = newSnow;
    frames.swap(data);
    bakeDetail();
    return true;
  }

private:
  using Profile = std::array<int, SandSim::W>;
  Profile surface(const std::vector<Point>& points, SandSim& bed, bool contacts = false) const {
    // A conservative height proxy for shadows and secondary contacts. The particles themselves
    // never get snapped to this grid, including multiple points in one cell.
    constexpr int floorY = SandSim::studioFloor;
    Profile top{};
    top.fill(floorY-1);
    for (auto p : points) {
      if (!column && std::abs(p.vy) > 0.65f) continue;
      for (int x = int(p.x)-1; x <= int(p.x)+1; ++x)
        top[x] = std::max(top[x], int(p.y));
    }
    if (radius > 0) {
      for (int x = 480; x < 800; ++x) {
        float dx = x+0.5f - SandSim::W*0.5f;
        float dy = std::sqrt(std::max(0.f, radius*radius - dx*dx));
        top[x] = std::max(top[x], floorY-1 + int(dy+0.5f));
      }
    }
    Profile supported = top;
    for (int x = 480; x < 800; ++x) {
      int h = std::min(top[x], std::max(top[x-2], top[x+2])+1);
      supported[x] = h;
      for (int y = floorY; y < 186; ++y) {
        int i = y*SandSim::W+x;
        bed.cells[i] = y <= h ? SandSim::make(1, uint32_t(i)&65535u) : 0;
        bed.rposX[i] = x+0.5f;
        bed.rposY[i] = y+0.5f;
      }
    }
    return contacts ? supported : top;
  }

  // Bake secondary motion once. Seeking, stepping and dropping presentation
  // frames all sample the same contacts, without changing the MPM cache.
  void bakeDetail() {
    SandSim fx;
    fx.initStudio();
    details.clear();
    details.resize(frames.size());
    for (int t = 3; t <= duration; ++t) {
      const auto& now = frames[t];
      auto h = surface(now, fx, true);
      fx.advanceEjecta();
      std::array<bool, SandSim::W/2> used{};
      for (size_t i = 0; i < frames[t-3].size(); ++i) {
        auto p = now[i];
        int x = int(p.x);
        float gap = p.y - (h[x]+1);
        if (gap < -2 || gap > 6 || used[x/2]) continue;
        auto prev = frames[t-1][i];
        auto before = frames[t-3][i];
        bool landing = prev.vy < -1.2f && p.vy >= -1.2f && before.vy < -1.6f;
        bool sliding = std::abs(prev.vx) < 0.38f && std::abs(p.vx) >= 0.38f &&
                       gap > -1.2f && gap < 1.5f;
        // A thin moving skin can abrade continuously below the speed
        // needed to launch a separate disk. Sample only downhill motion.
        float downhill = float(h[x-3] - h[x+3]);
        bool scuff = gap > -2 && gap < 0.6f && p.vx*downhill > 0.15f &&
                     std::abs(p.vx) > 0.09f && p.vy < 0.02f && (i+7*t)%23 == 0;
        if (!landing && !sliding && !scuff) continue;
        uint32_t id = uint32_t(i*40503 + t*7919) & 65535u;
        if (sliding && !landing && id%2 != 0) continue;
        if (float((id*2654435761u) >> 16) < 44000.f*moisture()) continue;
        used[x/2] = true;
        float loss = std::max(0.f, before.vy*before.vy - p.vy*p.vy);
        float energy = landing ? std::clamp(loss/3.f, 0.15f, 1.f) : 0.16f;
        float sign = std::abs(p.vx) > 0.1f ? std::copysign(1.f,p.vx) :
                     (downhill != 0 ? std::copysign(1.f,downhill) : (id & 1u ? 1.f : -1.f));
        float y = float(h[x]+1);
        float fines = 1.f - SandSim::grainSize(id);
        // A low, fast sheet and a slower fine fraction. Reserve space
        // for new collisions while older fines linger above the bed.
        float dry = 1.f - 0.94f*moisture();
        if (fx.puffs.size() < 1536) {
          float drift = 0.32f*p.vx + sign*(0.20f + 0.45f*fines);
          float abrasion = std::min(1.f, std::abs(p.vx));
          float strength = landing ? energy : 0.68f*abrasion;
          fx.puffs.push_back({p.x,y+1.3f,drift,0.11f+0.24f*strength,
                              strength*(0.19f+0.35f*fines)*dry,0});
          if (fx.puffs.size() < 1536 && (fines > 0.35f || (id & 2u)))
            fx.puffs.push_back({p.x,y+1.7f,drift*0.70f,0.21f+0.36f*strength*fines,
                                strength*(0.19f+0.42f*fines)*dry,0,true});
        }
        if (!landing && !sliding) continue;
        if (fx.ejecta.size() >= SandSim::maxEjecta) continue;
        float radius = 0.19f - 0.085f*fines;
        float vx = 0.34f*p.vx + sign*(0.2f+energy*(0.21f+0.54f*fines));
        float vy = energy*(0.24f+0.64f*SandSim::grainSize(id^0x32efu));
        // Only the high-energy tail clears the feed and the rough surface.
        bool bounce = landing && energy > 0.4f && id%4 == 0;
        if (bounce) {
          vx += sign*(0.35f+0.38f*fines);
          vy += 0.32f+0.31f*energy;
        }
        fx.ejecta.push_back({p.x,y+radius+(bounce ? 0.55f : 0.06f),vx,vy,id,0,radius,0});
      }
      fx.advanceDust();
      auto& d = details[t];
      d.grains = fx.ejecta;
      for (int j = 0; j < int(fx.dust.size()); ++j)
        if (fx.dust[j] > 0) d.dust.emplace_back(j, fx.dust[j]);
    }
  }

  // A continuous optical density field in display cells. Quadratic
  // splats keep the light probes smooth as points cross cell edges.
  struct Density {
    static constexpr int width = 320, height = 160;
    std::vector<float> field = std::vector<float>(width*height);
    static std::array<float,3> weights(float x) {
      float a = 0.5f-x, b = 0.5f+x;
      return {0.5f*a*a, 0.75f-x*x, 0.5f*b*b};
    }
    explicit Density(const std::vector<Point>& points) {
      // Validated clip bounds leave at least three cells on every side.
      for (auto p : points) {
        int x = int(p.x+0.5f), y = int(p.y+0.5f);
        auto wx = weights(p.x-x), wy = weights(p.y-y);
        for (int j = -1; j <= 1; ++j)
          for (int i = -1; i <= 1; ++i)
            field[(y+j)*width + x+i-480] += wx[i+1]*wy[j+1];
      }
    }
    float sample(float x, float y) const {
      int k = int(y)*width + int(x)-480;
      float u = x-int(x), v = y-int(y);
      return std::lerp(std::lerp(field[k], field[k+1], u),
                       std::lerp(field[k+width], field[k+width+1], u), v);
    }
    uint32_t probe(Point p, float side) const {
      float nearMass = sample(p.x+side, p.y+0.85f);
      float farMass = sample(p.x+side*2.1f, p.y+1.8f);
      float tau = 0.65f*nearMass + 0.35f*farMass;
      return uint32_t(127.f*tau/(tau+1.55f)+0.5f);
    }
  };

public:
  void build(int tick, SandSim& bed, SandFrame& frame, bool layers = true) const {
    tick = std::clamp(tick, 0, duration);
    const auto& points = frames[tick];
    auto top = surface(points, bed);
    const Density density(points);
    std::fill(bed.dust.begin(), bed.dust.end(), 0.f);
    for (auto [j, density] : details[tick].dust) bed.dust[j] = density;
    bed.ejecta.clear();
    frame.build(bed);
    auto& out = frame.instances;
    out.clear();
    // Stable material depth, far to near. Sort only the draw list so
    // collision events, lighting probes and mass stay on the 2D trajectory.
    auto seedFor = [](size_t i) { return uint32_t(i*40503+71) & 65535u; };
    std::array<size_t, 16> cursor{};
    if (layers) {
      for (size_t i = 0; i < points.size(); ++i) ++cursor[seedFor(i) >> 12];
      size_t start = 0;
      for (auto& count : cursor) {
        size_t n = count;
        count = start;
        start += n;
      }
    }
    out.resize(points.size()*4);
    // Bytes 253/254 select layered/flat MPM. Use 1/64-cell positions
    // and actual velocity in 1/1024-cell units for the shutter.
    for (size_t i = 0; i < points.size(); ++i) {
      auto p = points[i];
      uint32_t seed = seedFor(i);
      size_t slot = layers ? cursor[seed >> 12]++ : i;
      auto dst = out.data()+4*slot;
      // A fixed fractional delay per ID keeps time monotonic through
      // impact. Clamp to birth when a point has no earlier sample.
      Point draw = p;
      if (layers) {
        float rear = 1.f - seed/65535.f;
        float lag = 3.5f * rear;
        int a = tick-int(lag);
        while (a < tick && (a < 1 || frames[a].size() <= i)) ++a;
        int b = a > 1 && frames[a-1].size() > i ? a-1 : a;
        float f = lag-std::floor(lag);
        const auto& u = frames[a][i];
        const auto& v = frames[b][i];
        draw.x = std::lerp(u.x,v.x,f);
        draw.y = std::lerp(u.y,v.y,f);
        draw.vx = std::lerp(u.vx,v.vx,f);
        draw.vy = std::lerp(u.vy,v.vy,f);
      }
      uint32_t occ = uint32_t(std::clamp((top[int(p.x)]+1-p.y)*80,0.f,252.f));
      dst[0] = SandSim::packAdv(int(draw.x*64+0.5f), int(draw.y*64+0.5f));
      dst[1] = seed | ((layers ? 253u : 254u) << 16) | (occ << 24);
      // Studio coordinates fit in 10+8 bits. Keep both 7-bit light
      // probes in the instance so the light can move while paused.
      uint32_t uv = (spawn[i] & 1023u) | (((spawn[i] >> 16) & 255u) << 10);
      dst[2] = uv | (density.probe(p,-1) << 18) | (density.probe(p,1) << 25);
      dst[3] = SandSim::packAdv(int(draw.vx*1024), int(draw.vy*1024));
    }
    bed.ejecta = details[tick].grains;
    frame.appendEjecta(bed);
  }
};
