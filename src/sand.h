#pragma once
#include <cstddef>
#include <cstdint>
#include <vector>

// Minimal CPU falling-sand sim used only to feed the coloring experiment.
// Cell packing (uint32): bits 0..7 = type, bits 8..31 = per-grain seed.
// Types: 0 empty, 1 sand, 2 wall, 3 water. Row y=0 is the BOTTOM row.
// Baked procedural sand grain atlas (tileable Worley grains):
// R = grain tone, G = groove AO, B/A = dome normal xy. Full mip chain,
// rows pitched to 512B for direct upload. Returns false on failure.
bool generateSandAtlas(std::vector<uint8_t>& outPacked, int& outW, int& outH, int& outMips,
                       std::vector<uint32_t>& offsets, std::vector<uint32_t>& pitches);

struct SandSim {
  // Production-rendering target: fine grid (1280x720) + shader-faked sub-grain detail.
  static constexpr int W = 1280;
  static constexpr int H = 720;
  std::vector<uint32_t> cells;
  // Per-grain material (spawn) coordinates packed (x | y<<16), transported
  // with the grain on every swap: shader samples grain texture in this space
  // so texture advects with the sand instead of swimming through it.
  std::vector<uint32_t> adv;
  std::vector<int8_t> velx; // per-grain horizontal velocity (pour spread / slide momentum)
  // Velocity-integrated texture offset per grain (fixed point /16 cells),
  // accumulated from every displacement the grain makes, transported on swap.
  std::vector<int> texOX, texOY;
  // Per-grain sub-cell render position (float grid coords), smoothly relaxing
  // toward the occupied cell centre: splats are drawn here, not at cell centres.
  std::vector<float> rposX, rposY;
  bool frictionOn = true;   // disabled briefly during settle cleanup in initScene
  uint32_t rngState = 12345;
  uint32_t nextRand() { // xorshift32: fast in the hot CA loop
    uint32_t x = rngState;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    rngState = x;
    return x;
  }

  static uint8_t typeOf(uint32_t c) { return (uint8_t)(c & 0xFF); }
  static uint32_t make(uint8_t type, uint32_t seed) { return (uint32_t)type | (seed << 8); }

  void clear();
  void initScene();
  void initStudio();
  static constexpr int studioFloor = 36, studioNozzle = 145;
  bool studio = false;
  bool airborne(size_t i) const { return freeFall[i] >= 7 && velx[i] == 0 && texOX[i] == 0; }
  bool falling(int x, int y) const { return freeFall[y * W + x] != 0; }
  void pourStep(); // emit once per simulation tick, before step()
  static constexpr int nozzleY = H - 2;
  uint32_t pourTick = 0;
  // Dry impacts feed a low-resolution optical depth field in grid space.
  static constexpr int DustScale = 4;
  static constexpr int DustW = W / DustScale, DustH = H / DustScale;
  std::vector<float> dust;
  // Loose surface detail only. These do not support the simulated bed.
  struct Ejecta {
    float x, y, vx, vy;
    uint32_t seed;
    int age;
    float radius, angle;
  };
  static constexpr size_t maxEjecta = 4096;
  static constexpr int ejectaLife = 160;
  std::vector<Ejecta> ejecta;
  static float grainSize(uint32_t seed);
  void step(bool dry = true);
  void stepRange(int x0, int x1, int y0, int y1, bool dry = false); // bounded step (used by pour-growth)
  void stamp(int cx, int cy, int radius, uint8_t type, bool erase);
  uint32_t at(int x, int y) const {
    if (x < 0 || x >= W || y < 0 || y >= H) return make(2, 0); // out of bounds = wall
    return cells[(size_t)y * W + x];
  }
  uint32_t& atRef(int x, int y) { return cells[(size_t)y * W + x]; }
  uint32_t& advRef(int x, int y) { return adv[(size_t)y * W + x]; }
  static uint32_t packAdv(int x, int y) { return (uint32_t)(x & 0xFFFF) | ((uint32_t)(y & 0xFFFF) << 16); }
private:
  friend class MpmClip;
  struct Puff { float x, y, vx, vy, strength; int age; bool suspended = false; };
  std::vector<Puff> puffs;
  std::vector<uint8_t> freeFall;
  void impact(int x, int y, uint32_t seed, int distance);
  void advanceDust();
  void advanceEjecta();
};
