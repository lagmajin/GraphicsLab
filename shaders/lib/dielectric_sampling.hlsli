// x = primary reflection, y = primary transmission. Measure conditional L_i,
// including aerial transmittance, before either Fresnel or selection weights.
struct BranchStats {
  float2 count;
  float2 mean;
  float2 m2;
};

void observeBranch(inout BranchStats a, bool reflected, float value) {
  float2 selected = reflected ? float2(1,0) : float2(0,1);
  a.count += selected;
  float2 delta = (value - a.mean) * selected;
  a.mean += delta / max(a.count, 1);
  a.m2 += delta * (value - a.mean);
}

float2 branchVariance(BranchStats a) {
  return max(0, a.m2 / max(a.count - 1, 1));
}

// Shrink unreliable estimates toward a shared scale, including empty arms.
// Adapt conditional standard deviations; actual Fresnel masses vary per ray.
float branchOdds(BranchStats pilot) {
  float2 n = pilot.count;
  if (max(n.x, n.y) < 2) return 1;
  float pooled = dot(n, pilot.mean) / max(n.x + n.y, 1);
  float prior = max(abs(pooled) * 0.4, 1e-6);
  float2 variance = (max(0, pilot.m2) + 2 * prior * prior +
                     0.04 * n * pilot.mean * pilot.mean) / (max(n - 1, 0) + 2);
  return clamp(sqrt(variance.x / variance.y), 0.25, 4.0);
}

// Independent random rotation per block. Never change probabilities based
// on observations from the block currently being evaluated.
float branchStratum(int index, int size, uint phase) {
  uint slot = (phase >> 8) + (uint(index) << 24) / uint(size);
  return float(slot & 0xffffffu) * (1.0 / 16777216.0);
}
