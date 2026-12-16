// SandFrame appends a 1:4 optical depth grid after the six full-size
// fields and column heights. The host leaves iTime.y zero without dust.
float dustAt(int2 p, int2 dim) {
  int2 size = dim / 4;
  p = clamp(p, int2(0, 0), size - 1);
  return asfloat(SandGrid[6 * dim.x * dim.y + dim.x + p.y * size.x + p.x]);
}

float impactDust(float2 grid, int2 dim) {
  float2 g = grid * 0.25 - 0.5;
  int2 p = int2(floor(g));
  float2 f = frac(g);
  return lerp(lerp(dustAt(p, dim), dustAt(p + int2(1, 0), dim), f.x),
              lerp(dustAt(p + int2(0, 1), dim), dustAt(p + int2(1, 1), dim), f.x), f.y);
}
