// Shared by the sky and dry sand. W/S sets elevation, A/D moves across the sky.
float3 desertSun(float2 offset) {
  if (iTime.z > 0) return normalize(float3(offset.x - 0.83, max(0.05, offset.y + 0.92), 0.48));
  return normalize(float3(offset.x - 0.36, max(0.035, offset.y + 0.86), 0.36));
}

float lowSunWeight(float3 lightDir) {
  return 1.0 - smoothstep(0.12, 0.82, lightDir.y);
}
