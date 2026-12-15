// Standalone: c++ -std=c++20 -O2 tests/sand_atlas.cpp src/sand.cpp -o sand_atlas_test
#include <bitset>
#include <cstddef>
#include <cstdio>
#include "../src/sand.h"

int main() {
  std::vector<uint8_t> bytes;
  std::vector<uint32_t> offsets, pitches;
  int width, height, levels;
  if (!generateSandAtlas(bytes, width, height, levels, offsets, pitches) ||
      levels < 1 || width <= 0 || height <= 0) return 1;

  // Check the base level before filtering can hide binary quantization.
  std::bitset<256> tones;
  double sum = 0;
  for (int y = 0; y < height; ++y) {
    const auto row = offsets.at(0) + size_t(y) * pitches.at(0);
    for (int x = 0; x < width; ++x) {
      uint8_t tone = bytes.at(row + 4 * x);
      tones.set(tone);
      sum += tone;
    }
  }
  double mean = sum / (width * height);
  std::printf("Sand atlas: %zu distinct tones, mean %.2f\n", tones.count(), mean);
  return tones.count() >= 128 && mean > 100 && mean < 125 ? 0 : 1;
}
