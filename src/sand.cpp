#include <cstddef>
#include <cstring>
#include "sand.h"
#include <cmath>
#include <algorithm>
#include <array>

void SandSim::clear() {
  cells.assign((size_t)W * H, 0);
  adv.assign((size_t)W * H, 0);
  velx.assign((size_t)W * H, 0);
  texOX.assign((size_t)W * H, 0);
  texOY.assign((size_t)W * H, 0);
  rposX.assign((size_t)W * H, 0.0f);
  rposY.assign((size_t)W * H, 0.0f);
  freeFall.assign(cells.size(), 0);
  dust.assign(DustW * DustH, 0.0f);
  puffs.clear();
  ejecta.clear();
  rngState = 12345;
  studio = false;
  pourTick = 0;
  frictionOn = true;
}

void SandSim::initStudio() {
  clear();
  studio = true;
  for (int x = 0; x < W; ++x) atRef(x, studioFloor - 1) = make(2, 0);
}

void SandSim::initScene() {
  // The dune is GROWN by simulated pouring, not filled from an analytic profile:
  // flat desert floor first, then grains are poured from a slowly drifting source
  // and settle under the friction CA rule, forming natural avalanche lobes.
  clear();
  const float S = W / 960.0f;
  const int ground = (int)(112.0f * S);
  for (int x = 0; x < W; ++x) {
    int gh = ground + (int)std::lround(sinf((float)x * 0.95f / S) * 1.2f * S); // wind-rippled floor
    for (int y = 0; y < gh; ++y) {
      atRef(x, y) = make(1, nextRand() & 0xFFFF);
      advRef(x, y) = packAdv(x, y);
      rposX[(size_t)y * W + x] = x + 0.5f;
      rposY[(size_t)y * W + x] = y + 0.5f;
    }
  }
  const int pourBaseX = (int)(0.42f * W);
  const int pourY = ground + (int)(260.0f * S);
  const int pour2BaseX = (int)(0.68f * W);
  const int pour2Y = ground + (int)(190.0f * S);
  for (int iter = 0; iter < 2400; ++iter) { // long pour growth back to full height; runtime --pour grows it taller still
    // Multi-scale wind wander: slow drift swings + medium gusts + fine jitter
    // shift the pour point over time, so the grown crest/silhouette is
    // irregular (lobes and notches) instead of a clean cone profile.
    int wander = (int)(sinf((float)iter * 0.011f) * (16.0f * S) + sinf((float)iter * 0.047f + 1.7f) * (7.0f * S) +
                       sinf((float)iter * 0.19f) * (2.5f * S));
    int px = pourBaseX + (int)(iter * 0.10f) + wander; // stronger downwind drift -> asymmetric dune (gentle stoss, steep slip)
    if ((iter % 2) == 0)
      stamp(px + (int)(nextRand() % 41) - 20, pourY, (int)(5 * S) + 1, 1, false);
    if (iter > 600 && (iter % 180) == 0) // gust lobe dumped downwind of the crest: bulges the slip face
      stamp(px + (int)(90.0f * S) + (int)(nextRand() % 31) - 15, pourY - (int)(60.0f * S), (int)(4 * S) + 1, 1, false);
    int px2 = pour2BaseX + (int)((iter > 350 ? iter - 350 : 0) * 0.05f) +
              (int)(sinf((float)iter * 0.017f + 0.9f) * (10.0f * S) + sinf((float)iter * 0.09f) * (3.0f * S)); // second, smaller downwind pile
    if (iter > 350 && (iter % 3) == 0)
      stamp(px2 + (int)(nextRand() % 31) - 15, pour2Y, (int)(5 * S) + 1, 1, false);
    int rad = std::min(560, 50 + iter / 3);
    int x0 = std::min(px, px2) - rad, x1 = std::max(px, px2) + rad;
    stepRange(std::max(0, x0), std::min(W - 1, x1), std::max(1, ground - 8), std::min(H - 1, pourY + 12));
  }
  // settle: brief friction-off collapse (breaks stuck stamp discs / floaters),
  // then rest under the friction rule.
  frictionOn = false;
  for (int iter = 0; iter < 250; ++iter)
    stepRange(0, W - 1, std::max(1, ground - 8), H - 1);
  frictionOn = true;
  for (int iter = 0; iter < 200; ++iter)
    stepRange(0, W - 1, std::max(1, ground - 8), H - 1);
}

void SandSim::stamp(int cx, int cy, int radius, uint8_t type, bool erase) {
  for (int dy = -radius; dy <= radius; ++dy)
    for (int dx = -radius; dx <= radius; ++dx) {
      if (dx * dx + dy * dy > radius * radius) continue;
      int x = cx + dx, y = cy + dy;
      if ((studio && y < studioFloor) || x < 1 || x >= W - 1 || y < 1 || y >= H - 1) continue;
      uint32_t& c = atRef(x, y);
      if (erase) { freeFall[(size_t)y * W + x] = 0; c = 0; advRef(x, y) = 0; continue; }
      if (typeOf(c) == 0) {
        c = make(type, nextRand() & 0xFFFF);
        advRef(x, y) = packAdv(x, y); // material coord = spawn cell
        velx[(size_t)y * W + x] = (int8_t)((int)(nextRand() % 3) - 1); // spawn velocity spread
        texOX[(size_t)y * W + x] = 0;
        texOY[(size_t)y * W + x] = 0;
        rposX[(size_t)y * W + x] = x + 0.5f;
        rposY[(size_t)y * W + x] = y + 0.5f;
      }
    }
}

void SandSim::pourStep() {
  // A gently wandering feed with a dense core and sparse edges. Start with
  // zero lateral momentum; contact with the slope supplies it on impact.
  float t = float(pourTick++) / 60.0f;
  float cx = W * 0.54f + 5.0f * sinf(2.4f * t) + 1.4f * sinf(7.1f * t);
  float radius = 9.0f + 1.8f * sinf(4.1f * t) + 0.9f * sinf(11.3f * t);
  if (studio) {
    // Build a low shoulder, shift the feed across it, then ease back.
    auto ease = [t](float start, float duration) {
      float u = std::clamp((t - start) / duration, 0.0f, 1.0f);
      return u * u * (3.0f - 2.0f * u);
    };
    float sweep = -29.0f + 46.0f * ease(1.05f, 2.15f) - 5.0f * ease(4.15f, 1.25f);
    cx = W * 0.5f + sweep + 2.3f * sinf(2.3f * t) + 0.55f * sinf(6.7f * t);
    radius *= 0.66f + 0.09f * sinf(3.3f * t + 1.1f);
  }
  int y = studio ? studioNozzle : nozzleY;
  for (int x = int(cx) - 13; x <= int(cx) + 13; ++x) {
    float u = (x - cx) / radius;
    float chance = 0.83f * expf(-2.0f * u * u);
    if (nextRand() % 10000 >= chance * 10000.0f || typeOf(at(x, y)) != 0) continue;
    stamp(x, y, 0, 1, false);
    velx[(size_t)y * W + x] = 0;
  }
}

// Match hashf and the size channel of grainRadii in shaders/splat.hlsl.
static float grainHash(uint32_t n) {
  n = (n ^ (n >> 16)) * 0x45d9f3bu;
  n = (n ^ (n >> 16)) * 0x45d9f3bu;
  return float((n ^ (n >> 16)) & 0xFFFFFFu) / 16777216.0f;
}

float SandSim::grainSize(uint32_t seed) {
  return grainHash((seed & 0xffffu) * 777u + 3u);
}

void SandSim::impact(int x, int y, uint32_t seed, int distance) {
  // Only sustained falls raise dust. Use separate hashes so this visual
  // effect cannot change the simulation's random sequence.
  if (studio && distance >= 16) {
    // Most surface grains creep or roll. A small fraction bounce clear.
    int count = distance >= 42 ? 3 : 1;
    for (int j = 0; j < count && ejecta.size() < maxEjecta; ++j) {
      uint32_t id = (seed + 17239u * j) & 0xffffu;
      float dir = grainHash(id + 122u) < 0.5f ? -1.0f : 1.0f;
      bool bounce = j == 0 && grainHash(id + 825u) < 0.14f;
      float speed = (0.49f + 0.74f * grainSize(id)) * std::min(1.0f, distance / 60.0f);
      float radius = 0.105f + 0.085f * grainSize(id);
      ejecta.push_back({x + 0.5f + (j-1) * 0.30f, y + 0.6f + radius,
                        dir * speed * (bounce ? 1.0f : 0.36f),
                        bounce ? 0.25f + 0.42f * speed : 0.12f * speed,
                        id, 0, radius, 0.0f});
    }
  }
  if (distance < 12 || puffs.size() >= 512 || grainHash(seed + 17u) > 0.24f) return;
  float energy = std::min(1.0f, distance / 100.0f);
  float fines = 1.0f - grainSize(seed);
  float vx = (grainHash(seed + 73u) - 0.5f) * 2.2f;
  float vy = 0.19f + 0.56f * grainHash(seed + 149u);
  if (studio) {
    // Close-up: only the finest fraction lingers. Keep heavier ejecta low.
    vx *= 0.28f + 0.24f * fines;
    vy *= 0.17f + 0.32f * fines;
    energy *= 0.32f * energy;
  }
  puffs.push_back({x + 0.5f, y + 1.5f, vx, vy, energy * (0.40f + fines), 0});
}

// Equal-mass position constraints. Tangential displacement sticks inside
// the static cone, then slips at the lower dynamic friction coefficient.
static float frictionCorrection(float tangent, float penetration, float muS, float muD) {
  if (std::abs(tangent) <= muS * penetration) return tangent;
  return std::copysign(muD * penetration, tangent);
}

void SandSim::advanceEjecta() {
  if (ejecta.empty()) return;
  auto solid = [&](int x, int y) {
    auto type = typeOf(at(x, y));
    return type == 2 || (type == 1 && !falling(x, y));
  };
  std::erase_if(ejecta, [&](const Ejecta& e) {
    return solid(int(e.x), int(e.y)); // buried by the rising bed
  });
  struct Predicted { float x, y; int next; };
  std::vector<Predicted> q(ejecta.size());
  // Half-cell bins exceed the largest diameter. Hash collisions only
  // introduce distant candidates, which the squared distance rejects.
  std::array<int,8192> heads;
  auto bin = [](int x, int y) { return (uint32_t(x)*73856093u + uint32_t(y)*19349663u) & 8191u; };
  constexpr float dt = 0.25f;
  for (int step = 0; step < 4; ++step) {
    for (size_t i = 0; i < q.size(); ++i) {
      auto& e = ejecta[i];
      e.vy -= 0.096f * dt;
      q[i] = {e.x + e.vx * dt, e.y + e.vy * dt, -1};
    }
    for (int iteration = 0; iteration < 3; ++iteration) {
      heads.fill(-1);
      for (size_t i = 0; i < q.size(); ++i) {
        auto& a = q[i];
        const auto& e = ejecta[i];
        int bx = int(a.x * 2), by = int(a.y * 2);
        for (int y = by-1; y <= by+1; ++y)
          for (int x = bx-1; x <= bx+1; ++x)
            for (int j = heads[bin(x,y)]; j >= 0; j = q[j].next) {
              auto& b = q[j];
              const auto& other = ejecta[j];
              float dx = a.x - b.x, dy = a.y - b.y;
              float d2 = dx*dx + dy*dy, diameter = e.radius + other.radius;
              if (d2 >= diameter * diameter) continue;
              float d = std::sqrt(d2);
              float nx = d > 1e-6f ? dx/d : 1.0f, ny = d > 1e-6f ? dy/d : 0.0f;
              float overlap = diameter - d;
              float tangent = (e.x - other.x)*ny - (e.y - other.y)*nx;
              float slip = frictionCorrection(tangent, overlap, 0.58f, 0.37f);
              float cx = (nx*overlap + ny*slip)*0.5f;
              float cy = (ny*overlap - nx*slip)*0.5f;
              a.x += cx; a.y += cy;
              b.x -= cx; b.y -= cy;
            }
        int& first = heads[bin(int(a.x*2), int(a.y*2))];
        a.next = first;
        first = int(i);
      }
      // Resolve the bed last so a neighboring disk cannot push through it.
      for (size_t i = 0; i < q.size(); ++i) {
        auto& a = q[i];
        const auto& e = ejecta[i];
        int x = int(e.x), y = int(e.y);
        if (solid(x-1,y)) a.x = std::max(a.x, x + e.radius);
        if (solid(x+1,y)) a.x = std::min(a.x, x + 1 - e.radius);
        if (solid(x,y+1)) a.y = std::min(a.y, y + 1 - e.radius);
        if (solid(int(a.x), y-1) && a.y < y + e.radius) {
          float depth = y + e.radius - a.y;
          a.x -= frictionCorrection(a.x - e.x, depth, 0.43f, 0.22f);
          a.y = y + e.radius;
        }
      }
    }
    for (size_t i = 0; i < q.size(); ++i) {
      auto& e = ejecta[i];
      float dx = q[i].x - e.x, dy = q[i].y - e.y;
      e.angle -= dx / e.radius;
      e.vx = std::clamp(dx / dt, -1.5f, 1.5f);
      float vy = std::clamp(dy / dt, -1.5f, 1.5f);
      if (e.vy < -0.35f && vy > -0.02f) vy = std::max(vy, -0.26f * e.vy);
      e.vy = vy;
      e.x = q[i].x; e.y = q[i].y;
    }
  }
  for (auto& e : ejecta) ++e.age;
  std::erase_if(ejecta, [&](const Ejecta& e) {
    return e.age >= ejectaLife || solid(int(e.x), int(e.y));
  });
}

void SandSim::advanceDust() {
  // Small expanding kernels follow the updraft, then drift to the right.
  std::fill(dust.begin(), dust.end(), 0.0f);
  for (Puff& p : puffs) {
    p.x += p.vx;
    p.y += p.vy;
    if (p.suspended) {
      // Fine dust gradually follows the air instead of falling like ejecta.
      p.vx += (0.115f - p.vx) * 0.023f;
      p.vy -= 0.0014f;
    } else if (studio) {
      p.vx += (0.17f - p.vx) * 0.042f;
      p.vy -= 0.0025f;
    } else p.vx += (0.55f - p.vx) * 0.026f;
    p.vy *= p.suspended ? 0.981f : 0.962f;
    float t = float(++p.age) / (p.suspended ? 172.0f : 108.0f);
    float radius = (studio ? 4.0f + 11.0f * t : 5.0f + 24.0f * t) / DustScale;
    if (p.suspended) radius = (4.6f + 17.f*t) / DustScale;
    float strength = p.strength * 0.085f * (1.0f - t) * (1.0f - t) * std::min(1.0f, t * 20.0f);
    float x = p.x / DustScale - 0.5f, y = p.y / DustScale - 0.5f;
    for (int j = std::max(0, int(y - radius)); j <= std::min(DustH - 1, int(y + radius)); ++j)
      for (int i = std::max(0, int(x - radius)); i <= std::min(DustW - 1, int(x + radius)); ++i) {
        float w = std::max(0.0f, 1.0f - ((i-x)*(i-x) + (j-y)*(j-y)) / (radius*radius));
        dust[j * DustW + i] += strength * w * w;
      }
  }
  std::erase_if(puffs, [](const Puff& p) { return p.age >= (p.suspended ? 172 : 108); });
}

void SandSim::step(bool dry) {
  stepRange(0, W - 1, 1, H - 1, dry);
  if (dry) advanceDust();
  if (dry && studio) advanceEjecta();
}

void SandSim::stepRange(int x0, int x1, int y0, int y1, bool dry) {
  x0 = std::max(x0, 0); x1 = std::min(x1, W - 1);
  y0 = std::max(y0, 1); y1 = std::min(y1, H - 1);
  auto moveFrom = [&](int sx, int sy, int nx, int ny) -> bool {
    if (nx < 0 || nx >= W || ny < 0 || ny >= H || sx < 0 || sx >= W || sy < 0 || sy >= H) return false;
    uint32_t sc = atRef(sx, sy);
    uint32_t d = atRef(nx, ny);
    uint8_t st = typeOf(sc), dt = typeOf(d);
    bool canEnter = (dt == 0) || (st == 1 && dt == 3);
    if (!canEnter) return false;
    atRef(nx, ny) = sc; atRef(sx, sy) = d;
    std::swap(advRef(nx, ny), advRef(sx, sy)); // material coords travel with the grain
    std::swap(velx[(size_t)ny * W + nx], velx[(size_t)sy * W + sx]);
    std::swap(texOX[(size_t)ny * W + nx], texOX[(size_t)sy * W + sx]);
    std::swap(texOY[(size_t)ny * W + nx], texOY[(size_t)sy * W + sx]);
    std::swap(rposX[(size_t)ny * W + nx], rposX[(size_t)sy * W + sx]);
    std::swap(rposY[(size_t)ny * W + nx], rposY[(size_t)sy * W + sx]);
    if (dry && st == 1) {
      // Only vertical travel through air builds impact energy.
      auto& run = freeFall[(size_t)sy * W + sx];
      freeFall[(size_t)ny * W + nx] = (dt == 3 || (sy != ny && sx != nx))
          ? 0 : static_cast<uint8_t>(std::min(255, run + sy - ny));
      run = 0;
    }
    // Release loose detail only where an exposed packet actually slips.
    // The material hash avoids perturbing the bulk simulation RNG.
    if (studio && dry && st == 1 && ny < sy && nx != sx &&
        ejecta.size() < maxEjecta && !typeOf(at(sx, sy + 1)) && !typeOf(at(nx, sy))) {
      uint32_t id = ((sc >> 8) + uint32_t(ny) * 337u) & 65535u;
      if (grainHash(id + 711u) < 0.16f) {
        float r = 0.105f + 0.085f * grainSize(id);
        float vx = (nx > sx ? 1.0f : -1.0f) * (0.23f + 0.36f * grainSize(id));
        ejecta.push_back({nx + 0.5f, sy + r, vx, -0.04f, id, 0, r, 0});
      }
    }
    if (st == 1) { // velocity-integrated texture offset (fixed point /16 cells)
      texOX[(size_t)ny * W + nx] += (nx - sx) * 16;
      texOY[(size_t)ny * W + nx] += (ny - sy) * 16;
    }
    return true;
  };
  for (int y = y0; y <= y1; ++y) {
    bool leftFirst = (nextRand() & 1) != 0;
    for (int ix = x0; ix <= x1; ++ix) {
      int x = leftFirst ? ix : (x0 + x1 - ix);
      uint32_t c = atRef(x, y);
      uint8_t t = typeOf(c);
      if (t == 0 || t == 2) continue;
      int dir = (nextRand() & 1) ? 1 : -1;
      if (t == 1) {
        // fall straight down, keeping horizontal velocity (pour-stream spread)
        if (moveFrom(x, y, x, y - 1)) {
          // The studio camera is much closer. Accelerate through open
          // air and test every crossed cell so even thin walls stop a drop.
          if (studio && dry && !velx[(y - 1) * W + x]) {
            int extra = std::min(2, int(freeFall[(y - 1) * W + x]) / 9);
            for (int i = 1; i <= extra; ++i)
              if (!moveFrom(x, y - i, x, y - i - 1)) break;
          }
          int vx = velx[(size_t)(y - 1) * W + x];
          if (vx != 0) {
            // Larger grains retain more of the momentum acquired on a slope.
            uint32_t carry = dry ? uint32_t(37 + 55 * grainSize(c >> 8)) : 65u;
            if (nextRand() % 100 < carry && moveFrom(x, y - 1, x + vx, y - 1)) {
              // An airborne grain loses lateral velocity after a short hop.
              if (dry && freeFall[(size_t)(y - 1) * W + x + vx] >= 5 + int(14 * grainSize(c >> 8)))
                velx[(size_t)(y - 1) * W + x + vx] = 0;
            }
          }
          continue;
        }
        if (dry) {
          auto& run = freeFall[(size_t)y * W + x];
          if (run >= 12) impact(x, y, c >> 8, run);
          run = 0;
        }
        // A moving surface grain tends to continue down the same face.
        int momentum = velx[y * W + x];
        if (studio && dry && momentum) dir = momentum;
        // Unsupported corners slide freely. Inside a pile a coarse grain
        // has a higher chance of sliding over its smaller neighbors.
        bool moved = false;
        for (int dd : {dir, -dir}) {
          int nx = x + dd;
          if (nx < 0 || nx >= W) continue;
          uint8_t belowT = typeOf(at(nx, y - 1));
          if (belowT != 0 && belowT != 3) continue;
          bool sideEmpty = typeOf(at(nx, y)) == 0;
          if (!sideEmpty) {
            bool slippery = dry ? grainHash((c >> 8) + 831u) < 0.05f + 0.34f * grainSize(c >> 8)
                                : !frictionOn || ((c >> 8) % 100) < 22;
            if (!slippery || nextRand() % 100 >= 50) continue;
          }
          if (moveFrom(x, y, nx, y - 1)) {
            velx[(size_t)(y - 1) * W + nx] = (int8_t)dd; // momentum down the slope
            moved = true;
            break;
          }
        }
        if (moved) continue;
        // Break the grid's 45-degree staircase. A surface grain can
        // roll over a supported neighbor if the next two steps are clear.
        if (studio && dry && typeOf(at(x, y + 1)) == 0) {
          for (int d : {dir, -dir}) {
            if (typeOf(at(x + d, y)) || typeOf(at(x + d, y - 1)) != 1 ||
                typeOf(at(x + 2*d, y)) || typeOf(at(x + 3*d, y - 2))) continue;
            if (moveFrom(x, y, x + 2*d, y - 1)) {
              velx[(y - 1) * W + x + 2*d] = int8_t(d);
              moved = true;
              break;
            }
          }
          if (moved) continue;
        }
        // The leading edge can overshoot onto the table. Advance these
        // grains in a separate sweep so scan direction cannot double-step.
        if (studio && dry && y == studioFloor && momentum && !typeOf(at(x, y + 1))) continue;
        velx[(size_t)y * W + x] = 0; // supported: lose momentum
      } else { // water
        if (moveFrom(x, y, x, y - 1)) continue;
        if (moveFrom(x, y, x + dir, y - 1)) continue;
        if (moveFrom(x, y, x - dir, y - 1)) continue;
        for (int s = 1; s <= 7; ++s) {
          if (moveFrom(x, y, x + dir * s, y)) break;
          if (moveFrom(x, y, x - dir * s, y)) break;
        }
      }
    }
  }
  if (studio && dry && y0 <= studioFloor && studioFloor <= y1) {
    for (int d : {-1, 1}) {
      for (int x = d > 0 ? x1 : x0; x >= x0 && x <= x1; x -= d) {
        int i = studioFloor * W + x;
        if (typeOf(cells[i]) != 1 || velx[i] != d) continue;
        float carry = 0.35f + 0.55f * grainSize(cells[i] >> 8);
        if (typeOf(at(x, studioFloor + 1)) || nextRand() % 100 >= carry * 100 ||
            typeOf(at(x + d, studioFloor)) || !moveFrom(x, studioFloor, x + d, studioFloor))
          velx[i] = 0;
      }
    }
  }
  // Sub-cell render positions relax toward their cell centres (+ seed jitter),
  // so splats glide between cells instead of snapping cell-to-cell.
  for (int y = y0; y <= y1; ++y)
    for (int x = x0; x <= x1; ++x) {
      size_t i = (size_t)y * W + x;
      uint8_t t = typeOf(cells[i]);
      if (t != 1 && t != 3) continue;
      uint32_t sd = cells[i] >> 8;
      float jx = (float)(((sd * 1111u + 7u) * 2654435761u >> 8) & 0xFF) / 255.0f - 0.5f;
      float jy = (float)(((sd * 2222u + 13u) * 2654435761u >> 8) & 0xFF) / 255.0f - 0.5f;
      rposX[i] += ((x + 0.5f + jx * 0.6f) - rposX[i]) * 0.35f;
      rposY[i] += ((y + 0.5f + jy * 0.6f) - rposY[i]) * 0.35f;
    }
}

bool generateSandAtlas(std::vector<uint8_t>& outPacked, int& outW, int& outH, int& outMips,
                       std::vector<uint32_t>& offsets, std::vector<uint32_t>& pitches) {
  const int AW = 1024, AH = 1024, G = 64; // 64x64 Worley cells per tile
  auto hashc = [](int cx, int cy, uint32_t salt) {
    // Hash arithmetic wraps modulo 2^32, including both multiplications.
    return grainHash(uint32_t(cx) * 374761393u + uint32_t(cy) * 668265263u + salt * 974634u);
  };
  struct Vec2 { float x, y; };
  std::vector<uint8_t> level((size_t)AW * AH * 4);
  for (int y = 0; y < AH; ++y) {
    for (int x = 0; x < AW; ++x) {
      float px = (float)x / AW * G, py = (float)y / AH * G;
      int ci = (int)floorf(px), cj = (int)floorf(py);
      float f1 = 8.0f, f2 = 8.0f, idh = 0.0f;
      Vec2 mr{0.0f, 0.0f};
      for (int oy = -1; oy <= 1; ++oy)
        for (int ox = -1; ox <= 1; ++ox) {
          int ncx = ci + ox, ncy = cj + oy;
          int wx = ((ncx % G) + G) % G, wy = ((ncy % G) + G) % G;
          Vec2 pt{(float)ncx + 0.15f + 0.7f * hashc(wx, wy, 1),
                   (float)ncy + 0.15f + 0.7f * hashc(wx, wy, 2)};
          Vec2 r{pt.x - px, pt.y - py};
          float d = r.x * r.x + r.y * r.y;
          if (d < f1) { f2 = f1; f1 = d; mr = r; idh = hashc(wx, wy, 3); }
          else if (d < f2) { f2 = d; }
        }
      float edge = sqrtf(f2) - sqrtf(f1);
      float groove = edge < 0.0f ? 0.0f : (edge > 0.35f ? 1.0f : edge / 0.35f);
      groove = groove * groove * (3.0f - 2.0f * groove);
      // Preserve the old mean (~0.44) across consumers without clipping bright grains.
      float tone = 0.06f + 0.76f * idh;
      float ao = 0.62f + 0.38f * groove;
      float inv = 1.0f / sqrtf(mr.x * mr.x + mr.y * mr.y + 0.36f);
      float nx = -mr.x * 1.4f * inv, ny = -mr.y * 1.4f * inv;
      size_t o = ((size_t)y * AW + x) * 4;
      level[o + 0] = static_cast<uint8_t>(std::clamp(tone, 0.0f, 1.0f) * 255.0f + 0.5f);
      level[o + 1] = (uint8_t)(ao * 255.0f);
      level[o + 2] = (uint8_t)((nx * 0.5f + 0.5f) * 255.0f);
      level[o + 3] = (uint8_t)((ny * 0.5f + 0.5f) * 255.0f);
    }
  }
  // Pack mip chain with 512B row pitch.
  outW = AW; outH = AH;
  std::vector<uint8_t> cur = level;
  int cw = AW, ch = AH;
  offsets.clear(); pitches.clear();
  outPacked.clear();
  int levelIdx = 0;
  while (cw >= 1 && ch >= 1) {
    uint32_t pitch = (uint32_t)(((cw * 4) + 511) & ~511);
    offsets.push_back((uint32_t)outPacked.size());
    pitches.push_back(pitch);
    size_t base = outPacked.size();
    outPacked.resize(base + (size_t)pitch * ch, 0);
    for (int y = 0; y < ch; ++y)
      memcpy(outPacked.data() + base + (size_t)y * pitch, cur.data() + (size_t)y * cw * 4, (size_t)cw * 4);
    ++levelIdx;
    if (cw == 1 && ch == 1) break;
    int nw = std::max(1, cw / 2), nh = std::max(1, ch / 2);
    std::vector<uint8_t> nxt((size_t)nw * nh * 4);
    for (int y = 0; y < nh; ++y)
      for (int x = 0; x < nw; ++x) {
        int sr = 0, sg = 0, sb = 0, sa = 0;
        for (int dy = 0; dy < 2; ++dy)
          for (int dx = 0; dx < 2; ++dx) {
            int sx = std::min(cw - 1, x * 2 + dx), sy = std::min(ch - 1, y * 2 + dy);
            const uint8_t* s = &cur[((size_t)sy * cw + sx) * 4];
            sr += s[0]; sg += s[1]; sb += s[2]; sa += s[3];
          }
        uint8_t* d = &nxt[((size_t)y * nw + x) * 4];
        d[0] = (uint8_t)(sr / 4); d[1] = (uint8_t)(sg / 4); d[2] = (uint8_t)(sb / 4); d[3] = (uint8_t)(sa / 4);
      }
    cur.swap(nxt);
    cw = nw; ch = nh;
  }
  outMips = levelIdx;
  return true;
}
