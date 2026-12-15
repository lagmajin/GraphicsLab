#include "../src/sand_frame.h"
#include <algorithm>
#include <bit>
#include <cmath>
#include <cstdio>
#include <cstdlib>

static void require(bool ok, const char* message) {
  if (!ok) {
    std::fprintf(stderr, "%s\n", message);
    std::exit(1);
  }
}

static void drop(SandSim& s, int height) {
  s.clear();
  // A flat stone bed and an isolated row of grains with no lateral velocity.
  for (int x = 0; x < s.W; ++x) s.atRef(x, 20) = s.make(2, 0);
  for (int x = 560; x < 720; ++x) {
    s.stamp(x, 21 + height, 0, 1, false);
    s.velx[(21 + height) * s.W + x] = 0;
  }
}

// Mirror the vertical component of the studio shutter calculation in
// splat.hlsl. Validate the CPU position packing and damping it relies on.
static float renderDeltaY(const uint32_t* instance) {
  uint32_t seed = instance[1] & 65535u;
  uint32_t bits = (seed * 2222u + 13u) * 2654435761u;
  float jitter = (float((bits >> 8) & 255u) / 255.0f - 0.5f) * 0.6f;
  float target = float(instance[2] >> 16) + int16_t(instance[3] >> 16) / 16.0f + 0.5f + jitter;
  return (target - float(instance[0] >> 16) / 16.0f) * (0.35f / 0.65f);
}

static float peak(const SandSim& s) {
  return *std::max_element(s.dust.begin(), s.dust.end());
}

int main() {
  SandSim s;
  SandFrame frame;
  drop(s, 48);
  for (int i = 0; i < 48; ++i) s.step();
  require(peak(s) == 0, "Dust appeared before impact");
  for (int i = 0; i < 6; ++i) s.step();
  require(peak(s) > 0, "Sustained fall did not produce dust");
  frame.build(s);
  require(frame.hasDust && frame.crestY == 21, "Dry frame metadata mismatch");
  require(frame.instances.size() == 160 * 4, "Lost or duplicated grains");
  constexpr size_t pixels = s.W * s.H;
  constexpr size_t base = pixels * 6 + s.W;
  require(frame.grid.size() == base + s.dust.size(), "Incorrect GPU field offset");
  for (size_t i = 0; i < s.dust.size(); ++i) {
    float value = std::bit_cast<float>(frame.grid[base + i]);
    require(value == s.dust[i] && std::isfinite(value) && value >= 0, "Invalid packed dust");
    if (value > 0) {
      int x = int(i % s.DustW) * s.DustScale;
      require(x > 530 && x < 750, "Dust spawned away from impacts");
    }
  }
  auto previous = frame.instances;
  frame.build(s);
  require(previous == frame.instances, "Draw order changed on a paused frame");
  frame.build(s, true);
  require(!frame.hasDust && !frame.instances.empty(), "Unexpected underwater frame");
  frame.build(s, false, true);
  require(!frame.hasDust && frame.instances.empty(), "Unexpected heightfield frame");
  for (int i = 0; i < 110; ++i) s.step();
  require(peak(s) == 0, "Dust survived past its lifetime");

  drop(s, 5);
  for (int i = 0; i < 15; ++i) s.step();
  require(peak(s) == 0, "Short slide raised dust");
  drop(s, 48);
  for (int i = 0; i < 56; ++i) s.step(false);
  require(peak(s) == 0, "Underwater impact raised dry dust");
  s.clear();
  frame.build(s);
  require(frame.instances.empty() && frame.crestY == -1 && !frame.hasDust, "Stale empty frame");
  require(frame.grid[pixels] == 0xffffffffu, "Stale column heights");
  s.initStudio();
  frame.build(s);
  require(frame.instances.empty() && frame.crestY == s.studioFloor - 1, "Studio should start empty");
  s.stamp(s.W / 2, s.studioFloor, 5, 1, true);
  // A fall through several cells in one tick must stop at a one-cell shelf.
  for (int x = 559; x <= 720; ++x) s.stamp(x, 83, 0, 2, false);
  for (int x = 560; x < 720; ++x) {
    s.stamp(x, 125, 0, 1, false);
    s.velx[125 * s.W + x] = 0;
  }
  for (int t = 0; t < 15; ++t) s.step();
  const auto previousY = s.rposY;
  const auto previousCells = s.cells;
  s.step();
  frame.build(s);
  require(frame.instances.size() == 160 * 4 && (frame.instances[1] & (1u << 24)), "Missing airborne flag");
  for (size_t i = 0; i < frame.instances.size(); i += 4) {
    const auto* grain = frame.instances.data() + i;
    int x = grain[2] & 65535u;
    int y = int(grain[2] >> 16) + int16_t(grain[3] >> 16) / 16;
    int prev = y + 1;
    while (prev < s.H && !previousCells[prev * s.W + x]) ++prev;
    require(prev < s.H, "Lost previous drop position");
    float actual = s.rposY[y * s.W + x] - previousY[prev * s.W + x];
    // Half of a 1/16-cell packing unit times the damping ratio.
    require(std::abs(renderDeltaY(grain) - actual) < 0.017f, "Packed shutter velocity mismatch");
  }
  for (int t = 0; t < 12; ++t) s.step();
  require(peak(s) > 0, "Fast drop missed shelf impact");
  for (int x = 560; x < 720; ++x)
    require(s.typeOf(s.at(x, 84)) == 1, "Fast grain crossed a one-cell shelf");
  for (int t = 0; t < 30; ++t) s.step();
  frame.build(s);
  require(frame.instances.size() >= 160 * 4, "Missing settled shelf grains");
  for (size_t i = 0; i < 160 * 4; i += 4)
    require(std::abs(renderDeltaY(frame.instances.data() + i)) < 0.05f, "Stationary grain would blur");
  s.initStudio();
  int emitted = 0;
  bool sawBounce = false, sawRunout = false;
  for (int t = 0; t < 720; ++t) {
    if (t < 350) {
      s.pourStep();
      for (int x = 0; x < s.W; ++x) emitted += s.typeOf(s.at(x, s.studioNozzle)) == 1;
    }
    s.step();
    require(s.ejecta.size() <= s.maxEjecta, "Unbounded secondary particles");
    for (const auto& e : s.ejecta) {
      require(e.x >= 0 && e.x < s.W && e.y >= s.studioFloor && e.y < s.H,
              "Loose grain escaped the tabletop");
      sawBounce |= e.age > 2 && e.vy > 0;
      sawRunout |= e.y < s.studioFloor + 0.2f && std::abs(e.vx) > 0.05f;
    }
    if (t == 149 || t == 299) {
      frame.build(s);
      require(frame.instances.size() == (emitted + s.ejecta.size()) * 4,
              "Primary and secondary counts disagree");
      for (size_t i = emitted; i < frame.instances.size() / 4; ++i) {
        require(((frame.instances[i*4+1] >> 16) & 255u) == 255u, "Loose grain lost its render flag");
        const auto& e = s.ejecta[i - emitted];
        float radius = float(frame.instances[i*4+3] & 65535u) / 4096.0f;
        require(radius > 0 && radius <= e.radius + 0.00013f, "Invalid loose grain radius");
        if (e.age <= s.ejectaLife - 24)
          require(std::abs(radius - e.radius) < 0.00013f, "Render and contact radii disagree");
      }
    }
    if (t == 29) {
      frame.build(s);
      require(!frame.hasDust && frame.crestY == s.studioFloor - 1, "Airborne grains cast a floor shadow");
    }
  }
  frame.build(s);
  require(sawBounce && sawRunout, "Missing airborne or rolling detail");
  require(!frame.hasDust, "Dust persisted after settling");
  require(frame.crestX > s.W / 2 + 2, "Studio crest remained centered");
  require(emitted > 0 && frame.instances.size() == (emitted + s.ejecta.size()) * 4, "Studio lost sand");
  require(frame.crestY > s.studioFloor + 20 && frame.crestY < s.studioNozzle, "Unexpected pile height");
  for (int x = 0; x < s.W; ++x) {
    require(s.typeOf(s.at(x, s.studioFloor - 1)) == 2, "Brush erased the studio floor");
    require(s.typeOf(s.at(x, s.studioFloor - 2)) == 0, "Sand escaped below the floor");
  }
  // Contact across a bin boundary. Gravity acts equally on both disks.
  auto collide = [&](float shear) {
    s.initStudio();
    s.ejecta = {{639.84f, 60, 0.12f, shear, 1, 0, 0.15f, 0},
                {640.16f, 60, -0.12f, -shear, 2, 0, 0.15f, 0}};
    s.step();
    require(s.ejecta.size() == 2, "Contact lost a disk");
    const auto& a = s.ejecta[0];
    const auto& b = s.ejecta[1];
    require(std::hypot(a.x-b.x, a.y-b.y) >= 0.299f, "Contact left penetration");
    require(std::abs(a.x+b.x-1280) < 0.001f, "Contact shifted center of mass");
    return std::abs(a.vy-b.vy);
  };
  require(collide(0.015f) < 0.01f, "Weak shear did not stick");
  float slip = collide(0.18f);
  require(slip > 0.1f && slip < 0.36f, "Sliding contact did not dissipate shear");
  s.ejecta[0].age = s.ejectaLife - 1;
  s.step();
  require(s.ejecta.size() == 1 && s.ejecta[0].seed == 2, "Loose grain did not expire");
  s.clear();
  require(!s.studio, "Studio mode survived a clear");
  std::puts("Impact, decay, isolation and frame checks passed.");
}
