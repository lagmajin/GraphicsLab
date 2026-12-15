// c++ -std=c++20 -O2 tests/sand_pour.cpp src/sand.cpp -o sand_pour_test
#include <cstddef>
#include <cstdio>
#include "../src/sand.h"

int main() {
  SandSim sand;
  sand.initScene();
  int emitted = 0;
  // Stop well before the stream reaches the initial dune. Every emitted
  // grain should still be above y=530 and close to the nozzle centerline.
  for (int step = 0; step < 120; ++step) {
    sand.pourStep();
    for (int x = 0; x < sand.W; ++x)
      emitted += SandSim::typeOf(sand.at(x, int(sand.H * 0.94f))) == 1;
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
  return emitted > 0 && emitted == falling ? 0 : 1;
}
