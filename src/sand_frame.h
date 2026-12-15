#pragma once
#include "sand.h"

// CPU-side data common to both rendering backends and offline captures.
struct SandFrame {
  std::vector<uint32_t> grid, instances;
  int crestX = 0, crestY = -1;
  bool hasDust = false;
  void build(const SandSim& sand, bool underwaterMode = false, bool heightfieldMode = false);

  void appendEjecta(const SandSim& sand);

private:
  std::vector<int> dist, order;
  std::vector<int> counts;
  std::vector<uint16_t> depthKey;
};
