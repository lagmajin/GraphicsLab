// c++ -std=c++20 -O2 tests/sand_pour.cpp src/sand.cpp -o sand_pour_test
#include <cstddef>
#include <cstdio>
#include "../src/sand.h"
#include "../src/sand_showcase.h"

int main() {
  SandSim sand;
  sand.initScene();
  const auto start = sand;
  int emitted = 0;
  // Stop well before the stream reaches the initial dune. Every emitted
  // grain should still be above y=530 and close to the nozzle centerline.
  for (int step = 0; step < 120; ++step) {
    sand.pourStep();
    for (int x = 0; x < sand.W; ++x)
      emitted += SandSim::typeOf(sand.at(x, sand.nozzleY)) == 1;
    sand.step();
  }
  int falling = 0;
  for (int y = 530; y < sand.H; ++y) {
    for (int x = 0; x < sand.W; ++x) {
      if (SandSim::typeOf(sand.at(x, y)) != 1) continue;
      if (x < int(sand.W * 0.54f) - 20 || x > int(sand.W * 0.54f) + 20) return 1;
      ++falling;
    }
  }
  std::printf("Emitted %d, still in stream %d\n", emitted, falling);
  if (emitted <= 0 || emitted != falling) return 1;

  using namespace SandShowcase;
  auto finish = [&](int first) {
    for (int i = first; i < daylightSteps; ++i) {
      if (i < pourSteps) sand.pourStep();
      sand.step();
    }
  };
  finish(120);
  if (sand.pourTick != 350) return 1;
  const auto settled = sand;
  sand = start;
  finish(0);
  if (sand.cells != settled.cells || sand.rposX != settled.rposX ||
      sand.rposY != settled.rposY || sand.dust != settled.dust) {
    std::fprintf(stderr, "Reset did not reproduce the same showcase\n");
    return 1;
  }
  auto dawn = light(1, false);
  auto dusk = light(720, false);
  if (dawn.first >= 0 || dusk.first < 0.8f || light(360, false).second <= 0 ||
      light(900, false) != dusk || light(0, false) != dawn) return 1;
  for (int i = 1; i <= daylightSteps; ++i) {
    if (light(i, true) != std::pair{0.0f, -0.28f} ||
        light(i, false).first < light(i - 1, false).first) return 1;
  }
  std::puts("Showcase replay and light controls passed.");
  return 0;
}
