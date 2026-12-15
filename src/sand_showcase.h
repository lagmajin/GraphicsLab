#pragma once
#include <algorithm>
#include <cmath>
#include <utility>

namespace SandShowcase {
inline constexpr int pourSteps = 350;
inline constexpr int daylightSteps = 720;

// Sample at the end of each simulation step. Hold the last light while
// grains settle so playback and offline captures follow the same arc.
inline std::pair<float, float> light(int step, bool fixed) {
  if (fixed) return {0.0f, -0.28f};
  constexpr float pi = 3.14159265f;
  float phase = std::clamp(float(step - 1) / (daylightSteps - 1), 0.0f, 1.0f);
  float day = 0.5f - 0.5f * std::cos(phase * pi);
  return {0.94f * day - 0.10f, 0.76f * std::sin(day * pi) - 0.68f};
}
}
