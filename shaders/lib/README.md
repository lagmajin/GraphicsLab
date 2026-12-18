# ShaderLab reusable shader library (`shaders/lib`)

Small, dependency-free HLSL includes for physical cameras, sky/atmosphere scattering,
volumetric light, bloom and post-processing. They compile with DXC to both DXIL
(D3D12) and SPIR-V (Vulkan) and can be dropped into other HLSL projects.

All modules are header-only `.hlsli` files with include guards (`SHADERLAB_*_HLSLI`).
The demo in `shaders/examples/28_cinematic.hlsl` (also the default `shaders/main.hlsl`)
uses every module together.

## Conventions

- Scene units are **meters**; focal lengths, sensor heights and apertures are in **mm**.
- Pixel coordinates are `[0, resolution]` with origin at the **top-left** (matches
  `SV_POSITION` in D3D12 and Vulkan numbers in this harness).
- Directions passed as `sunDir` point **from the scene toward the sun**.
- Lighting is linear HDR. Apply exposure, tone mapping and sRGB conversion only at the end.
- `float3`/`float4` are used everywhere. No textures or constant buffers are declared
  by the library, except the explicit `Texture2D`/`SamplerState` arguments on the
  screen-space god-ray and multipass bloom functions.

## Modules

### `physical_camera.hlsli`
Thin-lens camera with physical focal length, sensor height and f-number.

| Function | Purpose |
|---|---|
| `slCameraRay(cam, pixel, resolution)` | Pinhole ray from a pixel |
| `slThinLensRay(cam, pixel, resolution, lensU, ro, rd)` | Thin-lens ray with aperture sample `lensU` in `[0,1)^2` for depth of field |
| `slVerticalFov(cam)` | Vertical field of view in radians |
| `slApertureRadius(cam)` | Entrance-pupil radius in meters (`f / (2N)`) |
| `slExposureScale(ev100, compensation)` | Scale linear radiance (`1 / (1.2 * 2^EV100)`) |
| `slEV100FromLuminance(luminance)` | Reflected-light EV100 estimate |
| `slShutterSeconds`, `slShutterOffset` | Shutter interval helpers for motion blur |

Depth of field: jitter `lensU` with a low-discrepancy sequence and average several
samples per pixel (8–16 for clean bokeh). Two samples look noisy; the demo uses
`AA_SAMPLES` combined spatial + lens samples.

### `atmosphere.hlsli`
Local plane-parallel single-scattering atmosphere with Rayleigh + Mie extinction and
Henyey-Greenstein aerosol phase.

| Function | Purpose |
|---|---|
| `slDefaultAtmosphere()` | Earth-like parameters (meters, sea-level coefficients) |
| `slAtmosphereSunTransmittance(a, p, sunDir)` | Color of sunlight reaching point `p` |
| `slAtmosphereSky(a, ro, rd, sunDir)` | In-scattered sky radiance along a ray |
| `slAtmosphereAerial(a, ro, rd, sunDir, tHit, out T)` | Aerial perspective for a surface hit |
| `slAtmosphereSunDisk(a, ro, rd, sunDir, angularRadius, boost)` | Crisp sun disk radiance |
| `slPhaseRayleigh`, `slPhaseHG` | Phase functions (also used by volumetrics) |

The model assumes a flat ground plane at `y=0` and clamps the sun/sample elevation at
`sunMinElevation` to stand in for Earth curvature near the horizon. This is stable in
`float` and fits low-altitude scenes; for planetary/space views use a curved model.
Tune `mieScattering`, `sunIntensity` and the sun elevation for the desired golden-hour
look, or keep the defaults for sea-level daylight.

### `volumetrics.hlsli`
Scattering helpers and two god-ray paths:

- **Screen-space radial god rays** (`slScreenSpaceGodRays` / `slScreenSpaceGodRaysColor`):
  radial blur from `sunUV` over an occlusion/bright-pass texture. Cheap, works from a
  depth or bright-pass mask in a post pass.
- **Analytic / raymarched volumetrics**:
  - `slPhaseHG`, `slPhaseRayleigh` (via `atmosphere.hlsli`)
  - `slBeerTransmittance(sigma, distance)`
  - `slRaymarchJitter(pixel, frame)` for per-pixel step jitter that hides banding
  - `slHomogeneousSingleScatter(...)` for a quick closed-form check

For heterogeneous mist, jitter the step phase and accumulate
`T_view * phase(view, sun) * sigmaS * density(p) * visibility(p) * L_sun * ds`
and attenuate the background by `exp(-tau)`. The demo uses quadratic step spacing
(dense near the camera) so thin pillar shadows resolve cleanly.

### `bloom.hlsli`
Multipass HDR bloom kernels plus a tiny gather helper:

| Function | Stage |
|---|---|
| `slBloomPrefilter(color, threshold, knee)` | Soft-knee threshold (Karis) |
| `slBloomDownsample13(src, samp, uv, texelSize)` | 13-tap downsample |
| `slBloomUpsampleTent(src, samp, uv, texelSize, radius)` | 3×3 tent upsample |
| `slBloomComposite(scene, bloom, intensity)` | Additive composite |
| `slBloomGaussianWeight(offset, sigma)` | Single-pass disk-gather weight |

Typical multipass chain: prefilter the HDR scene to a half-res buffer, downsample
through 4–6 mip levels with `slBloomDownsample13`, then upsample from the smallest
level back with `slBloomUpsampleTent`, accumulating levels, and composite with
`slBloomComposite`. Keep the bloom texture linear and apply exposure/tone mapping
after compositing. For single-pass shaders, gather a few Gaussian-weighted taps
(see `bloomGather` in the demo) over the bright sources only.

> Forward+/DLSS note: do not rely on naive bloom for supersampled outputs; render
> bloom from the same exposure domain as the scene, not from post-tonemap values.

### `post.hlsli`
| Function | Purpose |
|---|---|
| `slACESFilmic(x)` | Narkowicz ACES approximation |
| `slExposeAndToneMap(radiance, exposureScale)` | Exposure + filmic curve |
| `slWhiteBalance(color, tint)` | Simple linear tint / WB |
| `slSRGBToLinear`, `slLinearToSRGB` | IEC 61966-2-1 transfer |
| `slVignette(ndc, strength)` | Radial vignette |
| `slInterleavedGradientNoise(pixel)` | Stable dither pattern |
| `slDitherOutput(srgb, pixel, amplitude)` | 8-bit quantization dither |

## CPU-side constants
`include/shaderlab/render_settings.h` mirrors the camera, atmosphere, bloom and
god-ray parameter structs and exposes the exposure/FOV/aperture helpers for C++ code.

## Demo controls (`shaders/main.hlsl` / `examples/28_cinematic.hlsl`)
- Drag mouse: orbit camera
- `W/A/S/D`: sun azimuth / elevation
- `Q/E`: exposure compensation
- `Space`: pause, `R`: reset, `F`: fullscreen, `Esc`: quit

The previous studio scene is kept as `shaders/examples/29_studio.hlsl`.
