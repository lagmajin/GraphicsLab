#include "../src/mpm_clip.h"
#include <sstream>
#include <stdexcept>
#include <limits>

static void check(bool ok) {
  if (!ok) throw std::runtime_error("MPM replay check failed");
}

int main() {
  MpmClip clip;
  std::string bytes = "MPM1";
  uint32_t count = 2;
  // Two different material points in one display cell.
  float points[] = {120, 3, 0, 0, 120.25f, 3, -0.25f, 0};
  for (int t = 1; t <= MpmClip::duration; ++t) {
    bytes.append(reinterpret_cast<char*>(&count), 4);
    bytes.append(reinterpret_cast<char*>(points), sizeof(points));
  }
  auto load = [&](std::string s) {
    std::istringstream stream(s);
    return clip.load(stream);
  };
  check(load(bytes));
  check(!load(bytes.substr(0, bytes.size()-1)));
  check(!load(bytes+"x"));
  float nan = std::numeric_limits<float>::quiet_NaN();
  bytes.replace(8, 4, reinterpret_cast<char*>(&nan), 4);
  check(!load(bytes));
  count = 10001;
  bytes.replace(4, 4, reinterpret_cast<char*>(&count), 4);
  check(!load(bytes));

  SandSim bed;
  bed.initStudio();
  SandFrame frame;
  clip.build(720, bed, frame);
  check(frame.instances.size() == 8);
  check(frame.instances[0] != frame.instances[4]);
  check((frame.instances[0]&65535) == 640*64);
  check(((frame.instances[1]>>16)&255) == 253);
  check(int16_t(frame.instances[7]) == -320);
  // The second point lies to the right of the first. The two probes
  // must preserve that asymmetry without corrupting material coordinates.
  auto left = [](uint32_t word) { return (word >> 18) & 127u; };
  auto right = [](uint32_t word) { return word >> 25; };
  auto firstUV = frame.instances[2], secondUV = frame.instances[6];
  check((firstUV & 1023u) == 640 && ((firstUV >> 10) & 255u) == 36);
  check(right(firstUV) > left(firstUV));
  check(left(secondUV) > right(secondUV));
  auto last = frame.instances;
  clip.build(0, bed, frame);
  check(frame.instances.empty() && frame.crestY == 35);
  clip.build(1, bed, frame);
  check(frame.instances == last);

  // Three co-moving points, with a new ID born at tick 8. Depth
  // orders IDs 0,2,1. A seek must reconstruct the same draw list.
  bytes = "MPM1";
  for (int t = 1; t <= MpmClip::duration; ++t) {
    count = t < 8 ? 2 : 3;
    float x = 120 + 0.2f*std::min(t, 10);
    float line[] = {x,4,.2f,0, x,4,.2f,0, x,4,.2f,0};
    bytes.append(reinterpret_cast<char*>(&count), 4);
    bytes.append(reinterpret_cast<char*>(line), count*16);
  }
  check(load(bytes));
  clip.build(8, bed, frame);
  auto layered = frame.instances;
  check(layered.size() == 12);
  check((layered[0]&65535) < (layered[8]&65535));
  check((layered[8]&65535) < (layered[4]&65535));
  check((layered[5]&65535) == ((2*40503+71)&65535));
  clip.build(8, bed, frame, false);
  check(((frame.instances[1]>>16)&255) == 254);
  check(frame.instances[0] == frame.instances[4] && frame.instances[4] == layered[4]);
  clip.build(720, bed, frame);
  check(frame.instances[0] == frame.instances[8]);
  clip.build(8, bed, frame);
  check(frame.instances == layered);

  // One landing and one lateral release, separated on the surface.
  bytes = "MPM1";
  count = 2;
  for (int t = 1; t <= MpmClip::duration; ++t) {
    float pair[] = {120, 3.5f, 0, t < 5 ? -1.6f : 0.f,
                    130, 3.5f, t < 5 ? 0.f : 0.45f, 0};
    bytes.append(reinterpret_cast<char*>(&count), 4);
    bytes.append(reinterpret_cast<char*>(pair), sizeof(pair));
  }
  check(load(bytes));
  clip.build(4, bed, frame);
  check(!frame.hasDust && bed.ejecta.empty());
  clip.build(5, bed, frame);
  check(frame.hasDust && bed.ejecta.size() == 2);
  check(frame.instances.size() == 16 && ((frame.instances[9] >> 16) & 255u) == 255);
  check(bed.ejecta.back().vx > 0);
  auto dust = bed.dust;
  auto impact = frame.instances;
  clip.build(125, bed, frame);
  check(frame.hasDust);
  clip.build(185, bed, frame);
  check(!frame.hasDust);
  clip.build(720, bed, frame);
  check(!frame.hasDust && bed.ejecta.empty() && frame.instances.size() == 8);
  clip.build(5, bed, frame);
  check(frame.instances == impact && bed.dust == dust);

  // MPM2 shares the point stream, with the scene and five settings ahead of it.
  auto experiment = [&](uint32_t scene, float radius, float cohesion) {
    float settings[] = {0.61f, cohesion, 0.8f, 0.018f, radius};
    std::string data = "MPM2";
    data.append(reinterpret_cast<char*>(&scene), 4);
    data.append(reinterpret_cast<char*>(settings), sizeof(settings));
    return data + bytes.substr(4);
  };
  check(clip.playbackMode() == 1.f && clip.moisture() == 0);
  auto totalDust = [&]() {
    clip.build(5, bed, frame);
    float sum = 0;
    for (float density : bed.dust) sum += density;
    return sum;
  };
  float dry = totalDust();
  check(load(experiment(0, 0, 0.18f)));
  check(totalDust() < dry * 0.1f);
  // Remove the landing, leaving only the sliding contact.
  auto sliding = bytes;
  float zero = 0;
  for (int t = 0; t < 4; ++t)
    sliding.replace(20 + t * 36, 4, reinterpret_cast<char*>(&zero), 4);
  check(load(sliding));
  check(totalDust() > 0);
  check(load(experiment(1, 0, 0.09f)));
  check(clip.playbackMode() == 0.5f && clip.moisture() == 0.5f);
  check(load(experiment(2, 28, 0)));
  clip.build(0, bed, frame);
  check(clip.playbackMode() == 36 && frame.crestY == 70);
  check(!load(experiment(4, 0, 0)));
  check(!load(experiment(2, 0, 0)));
  check(!load(experiment(0, 28, 0)));
  check(!load(experiment(3, 0, nan)));
  check(clip.playbackMode() == 36);
  check(load(bytes) && clip.playbackMode() == 1);

  // MPM3 adds a material model id and the snow constitutive settings.
  auto snowClip = [&](uint32_t model, float friction, float mu) {
    uint32_t scene = 0;
    float settings[] = {friction, 0.f, 0.65f, 0.018f, 0.f,
                        mu, 16.f, 0.06f, 0.02f};
    std::string data = "MPM3";
    data.append(reinterpret_cast<char*>(&scene), 4);
    data.append(reinterpret_cast<char*>(&model), 4);
    data.append(reinterpret_cast<char*>(settings), sizeof(settings));
    return data + bytes.substr(4);
  };
  check(load(snowClip(1, 0, 8)));
  check(clip.snow() && clip.moisture() == 0 && clip.playbackMode() == 1);
  clip.build(5, bed, frame);
  check(frame.hasDust && bed.ejecta.size() == 2 && frame.instances.size() == 16);
  check(!load(snowClip(2, 0, 8)));
  check(!load(snowClip(1, 0.5f, 8)));
  check(!load(snowClip(1, 0, 1)));
  check(!load(snowClip(0, 0.61f, 8)));
  check(clip.snow() && clip.playbackMode() == 1);
  check(load(bytes) && !clip.snow());
}
