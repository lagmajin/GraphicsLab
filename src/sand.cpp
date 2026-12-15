#include <cstddef>
#include <cstring>
#include "sand.h"
#include <cmath>
#include <algorithm>

static float clampf(float v, float a, float b) { return v < a ? a : (v > b ? b : v); }
static float vnoise1d(float x) {
  float i = floorf(x), f = x - i;
  f = f * f * (3.0f - 2.0f * f);
  float a = sinf(i * 12.9898f) * 43758.5453f; a -= floorf(a);
  float b = sinf((i + 1.0f) * 12.9898f) * 43758.5453f; b -= floorf(b);
  return a + (b - a) * f;
}
static float gauss(float x, float c, float w) {
  float d = (x - c) / w;
  return expf(-d * d);
}
static float sstep(float a, float b, float v) {
  float t = clampf((v - a) / (b - a), 0.0f, 1.0f);
  return t * t * (3.0f - 2.0f * t);
}

// Egyptian-desert dune profile: long gentle windward (stoss) slope covered
// in wind ripples, a sharp crest, and a steep lee slip face. Lengths scale
// with the lean grid (S = W/960); ripple wavelength stays physical via /S.
static int terrainH(int x) {
  const float S = SandSim::W / 960.0f;
  const float ground = 112.0f * S;
  const float crestX = 0.42f * SandSim::W;
  const float peak = ground + 230.0f * S;

  float stossRun = 380.0f * S;
  float t1 = clampf(((float)x - (crestX - stossRun)) / stossRun, 0.0f, 1.0f);
  float ha = ground + (peak - ground) * powf(t1, 1.35f);

  float slipRun = 340.0f * S; // ~34deg repose with the friction rule
  float t2 = clampf(((float)x - crestX) / slipRun, 0.0f, 1.0f);
  float hb = peak - (peak - ground) * t2;

  float h = std::min(ha, hb);
  float toe = (h - ground) / (55.0f * S);
  float toeBlend = sstep(0.0f, 1.0f, toe);
  h = ground + (h - ground) * toeBlend;
  if (h < ground) h = ground;

  float slipZone = sstep(crestX - 10.0f * S, crestX + 35.0f * S, (float)x)
                 * (1.0f - sstep(crestX + 190.0f * S, crestX + 245.0f * S, (float)x));
  float rip = (sinf((float)x * 0.95f / S) * 0.9f * S + sinf((float)x * 2.1f / S + 1.1f) * 0.35f * S) * (1.0f - slipZone);
  float rough = 1.2f * S * sinf((float)x * 0.21f / S + 1.0f);
  float hv = sinf((float)x * 12.9898f) * 43758.5453f;
  float jitter = ((hv - floorf(hv)) * 2.0f - 1.0f) * S;
  // multi-octave silhouette irregularity (real dunes are never analytic)
  float prof = (5.0f * vnoise1d((float)x / (180.0f * S))
              + 4.0f * vnoise1d((float)x / (45.0f * S))
              + 1.2f * vnoise1d((float)x / (11.0f * S)) - 5.1f) * S;
  // avalanche lobes bulging along the slip face + notches beside the crest
  // (grain-flow tongues displace the profile; crest edge is never a clean line)
  float lobes = (6.0f * gauss((float)x, crestX + 120.0f * S, 45.0f * S)
               + 4.0f * gauss((float)x, crestX + 210.0f * S, 30.0f * S)
               + 5.0f * gauss((float)x, crestX + 85.0f * S, 26.0f * S)) * S;
  float notches = (-5.0f * gauss((float)x, crestX - 55.0f * S, 18.0f * S)
                   -4.0f * gauss((float)x, crestX + 70.0f * S, 14.0f * S)) * S;
  return (int)(h + rip + rough * toeBlend + jitter + prof * (0.35f + 0.65f * toeBlend)
               + lobes * toeBlend + notches);
}

void SandSim::initScene() {
  // The dune is GROWN by simulated pouring, not filled from an analytic profile:
  // flat desert floor first, then grains are poured from a slowly drifting source
  // and settle under the friction CA rule, forming natural avalanche lobes.
  cells.assign((size_t)W * H, 0);
  adv.assign((size_t)W * H, 0);
  velx.assign((size_t)W * H, 0);
  texOX.assign((size_t)W * H, 0);
  texOY.assign((size_t)W * H, 0);
  rposX.assign((size_t)W * H, 0.0f);
  rposY.assign((size_t)W * H, 0.0f);
  rngState = 12345;
  pourTick = 0;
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
      if (x < 1 || x >= W - 1 || y < 1 || y >= H - 1) continue;
      uint32_t& c = atRef(x, y);
      if (erase) { c = 0; advRef(x, y) = 0; continue; }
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
  int y = int(H * 0.94f);
  for (int x = int(cx) - 13; x <= int(cx) + 13; ++x) {
    float u = (x - cx) / radius;
    float chance = 0.83f * expf(-2.0f * u * u);
    if (nextRand() % 10000 >= chance * 10000.0f || typeOf(at(x, y)) != 0) continue;
    stamp(x, y, 0, 1, false);
    velx[(size_t)y * W + x] = 0;
  }
}

void SandSim::step() { stepRange(0, W - 1, 1, H - 1); }

void SandSim::stepRange(int x0, int x1, int y0, int y1) {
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
          int vx = velx[(size_t)(y - 1) * W + x];
          if (vx != 0 && (nextRand() % 100) < 65) moveFrom(x, y - 1, x + vx, y - 1);
          continue;
        }
        // Diagonal slide with friction: free if the side cell is empty
        // (unsupported corner / steep face), otherwise only slippery grains
        // (per-grain friction from seed) slide, and slowly. This holds the
        // pile near a realistic ~34deg repose instead of relaxing to 45deg.
        bool slippery = !frictionOn || ((c >> 8) % 100) < 22;
        bool moved = false;
        for (int dd : {dir, -dir}) {
          int nx = x + dd;
          if (nx < 0 || nx >= W) continue;
          uint8_t belowT = typeOf(at(nx, y - 1));
          if (belowT != 0 && belowT != 3) continue;
          bool sideEmpty = typeOf(at(nx, y)) == 0;
          if (!sideEmpty && !(slippery && (nextRand() % 100) < 50)) continue;
          if (moveFrom(x, y, nx, y - 1)) {
            velx[(size_t)(y - 1) * W + nx] = (int8_t)dd; // momentum down the slope
            moved = true;
            break;
          }
        }
        if (moved) continue;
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
  auto hashf = [](uint32_t n) {
    n = (n ^ (n >> 16)) * 0x45d9f3bu;
    n = (n ^ (n >> 16)) * 0x45d9f3bu;
    return (float)((n ^ (n >> 16)) & 0xFFFFFFu) / 16777216.0f;
  };
  auto hashc = [&](int cx, int cy, uint32_t salt) {
    uint32_t h = (uint32_t)(cx * 374761393 + cy * 668265263) + salt * 974634u;
    return hashf(h);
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
