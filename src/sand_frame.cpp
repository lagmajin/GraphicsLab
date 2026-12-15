#include "sand_frame.h"
#include <algorithm>
#include <cmath>
#include <cstring>

void SandFrame::build(const SandSim& sand, bool underwaterMode, bool heightfieldMode) {
  // Upload layout: [cells W*H][per-column top height W][distance-to-air W*H]
  // Distance field is computed sim-side (2-pass chamfer, units of half-cells):
  // sources = empty or water cells. The shader uses it as "exposure" so mass
  // shading stays cohesive instead of being faked per-column in the fragment.
  auto& upload = grid;
  const int SW = SandSim::W, SH = SandSim::H;
  const int INF = 1 << 28;
  dist.assign((size_t)SW * SH, INF);
  for (int i = 0; i < SW * SH; ++i) {
    uint8_t tt = SandSim::typeOf(sand.cells[(size_t)i]);
    if (tt == 0 || tt == 3) dist[(size_t)i] = 0;
  }
  auto dAt = [&](int x, int y) -> int& { return dist[(size_t)y * SW + x]; };
  for (int y = 0; y < SH; ++y)
    for (int x = 0; x < SW; ++x) {
      int d = dAt(x, y);
      if (x > 0) d = std::min(d, dAt(x - 1, y) + 2);
      if (y > 0) d = std::min(d, dAt(x, y - 1) + 2);
      if (x > 0 && y > 0) d = std::min(d, dAt(x - 1, y - 1) + 3);
      if (x + 1 < SW && y > 0) d = std::min(d, dAt(x + 1, y - 1) + 3);
      dAt(x, y) = d;
    }
  for (int y = SH - 1; y >= 0; --y)
    for (int x = SW - 1; x >= 0; --x) {
      int d = dAt(x, y);
      if (x + 1 < SW) d = std::min(d, dAt(x + 1, y) + 2);
      if (y + 1 < SH) d = std::min(d, dAt(x, y + 1) + 2);
      if (x + 1 < SW && y + 1 < SH) d = std::min(d, dAt(x + 1, y + 1) + 3);
      if (x > 0 && y + 1 < SH) d = std::min(d, dAt(x - 1, y + 1) + 3);
      dAt(x, y) = d;
    }

  // [cells][column heights][distance][spawn][velocity][displacement][position][dust]
  constexpr size_t base = size_t(SW) * SH * 6 + SW;
  static_assert(base + SandSim::DustW * SandSim::DustH <= 6000000);
  upload.resize(base + sand.dust.size());
  std::copy(sand.cells.begin(), sand.cells.end(), upload.begin());
  std::fill_n(upload.begin() + SW * SH, SW, 0xffffffffu);
  hasDust = !underwaterMode && !heightfieldMode &&
            std::any_of(sand.dust.begin(), sand.dust.end(), [](float d) { return d > 0; });
  std::memcpy(upload.data() + base, sand.dust.data(), sand.dust.size() * sizeof(float));

  {
    int bestX = 0, bestY = -1;
    for (int x = 0; x < SW; ++x)
      for (int y = SH - 1; y >= 0; --y) {
        uint8_t tt = SandSim::typeOf(sand.at(x, y));
        // A falling stream must not move the dune crest (dust and wind masks).
        // Settled centers lie 0.2..0.8 cells above the bottom. Allow a
        // little settling lag and require support below the candidate.
        if (tt == 1 && !underwaterMode && !heightfieldMode && y > 0) {
          size_t idx = (size_t)y * SW + x;
          if (sand.rposY[idx] > y + 0.9f || SandSim::typeOf(sand.cells[idx - SW]) == 0)
            continue;
        }
        if (sand.studio && tt == 1 && sand.falling(x,y)) continue;
        if (tt == 1 || tt == 2) {
          upload[(size_t)SW * SH + x] = (uint32_t)y;
          if (y > bestY) { bestY = y; bestX = x; }
          break;
        }
      }
    crestX = bestX;
    crestY = bestY;
  }
  // Counting sort at 1/64-cell precision (the shader sees positions at
  // 1/16). The extra bins cover the seeded +/-6-cell layer jitter.
  constexpr int bins = (SH + 14) * 64;
  static_assert(bins < 65536);
  counts.assign(bins, 0);
  depthKey.resize(SW * SH);
  int grainCount = 0;
  for (int i = 0; i < SW * SH; ++i) {
    auto* dst = upload.data() + SW + i;
    dst[SW * SH] = uint32_t(std::min(dist[i], 255));
    dst[SW * SH * 2] = sand.adv[i];
    dst[SW * SH * 3] = uint32_t(sand.velx[i] + 128);
    dst[SW * SH * 4] = uint16_t(sand.texOX[i]) | (uint32_t(uint16_t(sand.texOY[i])) << 16);
    // Render coordinates are nonnegative, so rounding needs only a half-unit bias.
    uint32_t rx = uint32_t(sand.rposX[i] * 16.0f + 0.5f);
    uint32_t ry = uint32_t(sand.rposY[i] * 16.0f + 0.5f);
    dst[SW * SH * 5] = rx | (ry << 16);
    if (heightfieldMode || SandSim::typeOf(sand.cells[i]) != 1) continue;
    uint32_t seed = (sand.cells[i] >> 8) & 0xffffu;
    float layer = float((seed * 2654435761u) >> 16) / 65536.0f;
    float z = sand.rposY[i] + (underwaterMode ? 0.0f : 12.0f * (layer - 0.5f));
    depthKey[i] = uint16_t((z + 7.0f) * 64.0f);
    ++counts[depthKey[i]];
    ++grainCount;
  }
  instances.clear();
  if (!grainCount) return;

  int offset = 0;
  for (int& count : counts) {
    int length = count;
    count = offset;
    offset += length;
  }
  order.resize(grainCount);
  for (int i = 0; i < SW * SH; ++i) {
    if (SandSim::typeOf(sand.cells[i]) == 1)
      order[counts[depthKey[i]]++] = i;
  }
  {
    auto& inst = instances;
    inst.reserve(order.size() * 4);
    for (int idx : order) {
      int cx = idx % SW, cy = idx / SW;
      int occN = 0;
      if (SandSim::typeOf(sand.at(cx - 1, cy)) == 1) ++occN;
      if (SandSim::typeOf(sand.at(cx + 1, cy)) == 1) ++occN;
      if (SandSim::typeOf(sand.at(cx, cy - 1)) == 1) ++occN;
      if (SandSim::typeOf(sand.at(cx, cy + 1)) == 1) ++occN;

      uint32_t seed = (sand.cells[(size_t)idx] >> 8) & 0xFFFF;
      uint32_t w1 = seed | ((uint32_t)(sand.velx[(size_t)idx] + 128) << 16) |
                    ((uint32_t)(occN * 63) << 24);
      // Distinguish a sustained drop from the render lag of a sliding grain.
      if (sand.studio) w1 = (w1 & ~(1u << 24)) | (uint32_t(sand.airborne(idx)) << 24);
      inst.push_back(grid[SW * SH * 5 + SW + idx]);
      inst.push_back(w1);
      inst.push_back(sand.adv[(size_t)idx]);
      inst.push_back(grid[SW * SH * 4 + SW + idx]);
    }
  }
  if (sand.studio && !underwaterMode) appendEjecta(sand);
}

void SandFrame::appendEjecta(const SandSim& sand) {
  // Velocity byte 255 is reserved for single-grain secondary instances.
  for (const auto& e : sand.ejecta) {
    instances.push_back(uint32_t(e.x * 16 + 0.5f) | (uint32_t(e.y * 16 + 0.5f) << 16));
    instances.push_back(e.seed | (255u << 16));
    instances.push_back(SandSim::packAdv(int(e.x), int(e.y)));
    float fade = std::min(1.0f, (SandSim::ejectaLife - e.age) / 24.0f);
    uint32_t radius = uint32_t(e.radius * fade * 4096 + 0.5f);
    uint32_t angle = uint32_t(int(e.angle * (65536.0f / 6.2831853f))) & 65535u;
    instances.push_back(radius | (angle << 16));
  }
}
