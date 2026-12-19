# Sand references used for the desert look

In desert mode, `shaders/examples/03_sand.hlsl` fills the gaps between grains.
Tune the visible grains in `shaders/splat.hlsl`. In `desertMineral`, the two
`tint` endpoints control pale and iron-rich deposits, and the `species`
thresholds set mineral proportions. The seed and spawn coordinates stay
with the grain. In `PSMain`, `sun` controls slope lighting and `frost`
controls surface highlights.

To check motion, pour sand across the crest and follow the pale grains
down the slope. With the scene settled, vary the horizontal light offset
(`iTweakB.x`) across +0.36 to check that the brighter face switches sides.

## 2D MLS-MPM replay (`-Mpm`)

The offline WGSL solver uses a 240 × 112 background grid and eight substeps
per 60 Hz frame. Unit-mass material points carry position, velocity, an
affine velocity field and elastic deformation. The quadratic B-spline
stencil transfers mass and stress-corrected momentum to nine nodes per
point. Atomic sums use 16 fractional bits. Grid velocities receive gravity
and frictional floor contact before transfer back to the material points.

The material model uses a pressure-dependent yield limit in
principal logarithmic strain space. Cohesion adds shear strength at zero
pressure and permits tension up to half the cohesion setting. The damp
preset uses this approximation without a fluid phase. A semicircular
collider projects inward grid velocity onto the tangent, applies friction
and corrects residual penetration after the particle update. Its radius
in display cells is 1.25 times the solver radius.

During gather, interpolate nodal mass with the velocity weights to
estimate points per grid cell. Below 3.5 points per cell, relax excess
elastic compression by scaling both eigenvalues of B equally. This
allows loaded loose sand to pack without springing all the way back.
The contact damping and small static dead band depend on local speed
and density. A second damping term approximates rolling resistance for
slow, nearly rigid patches. It estimates support from the vertical
velocity change relative to a free-fall substep, then tapers off with
increasing speed or deviatoric strain rate. This local approximation
does not latch points to a position or depend on the playback clock.
New impacts can mobilize settled points at any time.
These thresholds assume unit point mass and the current grid spacing.

### Rate-dependent granular friction

[Jop, Forterre & Pouliquen (2006), equations 1–2](https://arxiv.org/abs/cond-mat/0612110)
relate friction to the inertial number. Equal translation of an entire
packet contributes no shear to this law. In solver units with unit solid
density, use `I = d * plasticShearRate / sqrt(P)` for positive pressure.
The flowing friction is `mu_s + (mu_2 - mu_s) * I / (I_0 + I)`.

Following [Dunatunga & Kamrin (2015), section 3](https://arxiv.org/abs/1411.5447),
`returnShear` solves for shear stress and plastic rate together. The
difference between trial and returned shear stress is G times the
substep duration times plastic shear rate. Below yield, retain the trial
stress. Above yield, solve the quadratic for stress above the static
limit using the rationalized smaller root. At zero or negative pressure,
skip the inertial term and retain the existing cohesive limit.

ShaderLab keeps its 2D elastic log-strain update, compaction and contact
damping. Only the shear return uses this implicit law. The pressure ramp
for static friction (0.61 to 1 times the preset), dynamic increment
(0.38 times the preset) and effective diameter (0.48 grid cells) are
scene tuning. I_0 = 0.279 comes from the glass bead example in Jop et al.
These values do not establish a physical calibration for real sand.

Run `python tools/mpm/test_scenes.py --gpu` to compare the shader's
returned stress with the flow equation for 60 dry and cohesive cases.

For a freshly baked default pour, run `python tools/mpm/check.py --settling`.
At ticks 400–500 it compares counts of descending, laterally moving
points near the smoothed surface and more than six cells below it.
This is a regression check for the default pour. It also measures points per cell in the central 40 × 10 region at the floor,
mean particle speed and the vertical range of the center of mass over
the last 120 frames. It also limits the fraction of points displaced by
more than 0.1 cell between 10 and 12 seconds to under 2%. Old clips still replay their original trajectories.

This is an illustrative material with
a compression cap, a speed bound and no hardening. It has no calibrated
physical scale. The grid spacing maps to 1.25 display cells. For background
on the transfer see [Hu et al., 2018](https://yuanming.taichi.graphics/publication/2018-mlsmpm/).

### Snow material

Snow uses the fixed corotated elastoplastic model of
[Stomakhin et al. (2013)](https://doi.org/10.1145/2461912.2461948) in the
same 2D MLS-MPM solver. The particle stores the elastic deformation
gradient `F_e` instead of the sand's left Cauchy-Green tensor. Each
substep forms `F_trial = (I + dt C) F_e`, takes the polar decomposition
`F_trial = R S`, and diagonalizes the symmetric `S = V diag(s) V^T`.
The singular values are clamped to `[1 - compression, 1 + tension]`.
The clamped `F_e = R V diag(s_clamped) V^T` is stored back, and the
symmetric stress `P F_e^T` uses
`P = 2 mu (F_e - R) + lambda (J - 1) J F_e^{-T}` with `J = det F_e`.

This is the paper's plastic flow rule with a fixed corotated elastic
response. The 2D solver keeps the limits constant per material and does
not implement compression hardening or tension softening. The solver
uses explicit substeps with the same gravity, floor friction, walls and
dome collider as sand. The presets are tuned in grid units and are not a
physical calibration. A negative determinant resets the trial gradient
to identity to avoid inversion. Snow playback uses the same cache and
secondary dust path as sand, with white grains and snow dust selected
by a negative moisture value in `iTweakA.z`.

The small paired 2D/3D column experiment in `tools/mpm/slab.py` also
supports snow with `--material snow --preset powder|packed|wet`. It uses
the same singular-value clamp in two or three dimensions with NumPy's
batched SVD. The 3D grid adds 27-node B-spline transfer and a free depth
axis. Because the slab column is smaller and has unit density, its snow
moduli are scaled by 1/8 to keep a comparable stress-to-weight ratio.
The browser viewer switches to snow colors and labels from the recorded
material and preset.

The high-resolution 3D experiment in `tools/mpm/bake3d.py` runs on the
grid in `tools/mpm/snow3d.wgsl`: a 96 x 80 x 96 grid, 102,400 particles
(eight per cell, mass 1/8, density 1), 27-node quadratic B-spline
transfer and eight substeps per 60 Hz frame. It adds the paper's
hardening and softening: the particle stores `J_p = det F_p`, updated as
`J_p <- J_p det(F_trial) / det(F_e)`, and the Lamé parameters become
`mu = mu0 exp(xi (1 - J_p))`, `lambda = lambda0 exp(xi (1 - J_p))`.
The exponent is clamped to [-1.5, 1.5] for stability. The 3D polar
rotation uses five Newton iterations `R <- (R + R^-T) / 2`; the symmetric
`R^T F` is diagonalized by five Jacobi sweeps. The presets scale the 2D
snow moduli by 1/8 for the unit-density, 32-cell-high block. Floor
friction, walls and a speed limit match the 2D solver. For visualization,
the all-particle positions are splatted to a 97 x 81 x 97 density grid
with a trilinear kernel and one pass of separable [1,2,1] smoothing.
Surface Nets extract a quad mesh at iso-density 4.0 (half the interior
particle density 8), and the density gradient gives outward normals.
The browser viewer renders this mesh with WebGL lighting, orbit and zoom
controls and 30 fps playback. Vertices are quantized to 1/256 cell,
normals to int8 and indices to uint16; the concatenated buffers are
gzipped into an HTML file. The default `rolling` scene drops the block
from y = 30 onto a sphere at (48, 9, 48) of radius 9 cells that slides
along x as `move * sin(omega * t)` and rolls without slip (`move` = 6
cells, period 280 frames in shader time). The `sphere` scene holds the
sphere static and the `collapse` scene keeps the block on the floor with
no obstacle. Grid nodes inside the sphere get zero velocity, and
particle positions inside it are projected back to the sphere surface.
A dark lit sphere is drawn in the viewer. The reported width, height and
spray measurements below were taken on the static `sphere` scene. Snow dust is taken from particles on the low-density
surface (density below 0.75 x iso) that move faster than 0.45 cell per
substep, at most 1,600 per frame, and drawn as soft alpha points after
the mesh. The sphere scene has about 4,800 vertices and 9,600 triangles
initially and about 7,100 vertices and 14,200 triangles at 3 s; its
HTML file is about 11.5 MB. At 3 s the block spans about 37.7 cells
(5-95% width) and its 99th height percentile is 24.6 cells; the cap on
the sphere reaches 27.8 cells. Sampled particles stay at least 9.0
cells from the sphere center. The NPZ stores sampled particle positions
and times, not the mesh or dust. The sphere is the only obstacle (static
in `sphere`, prescribed rolling motion in `rolling`); multiple materials
and an implicit solver are not implemented, and the 2D and slab snow
solvers remain unchanged.

The little-endian cache begins with ASCII MPM3, followed by a uint32
scene index (pour, column, dome, jets in that order, starting at 0), a
uint32 material model (0 = sand, 1 = snow) and nine float32 settings
(friction, cohesion, floor friction, gravity, radius, mu, lambda,
compression limit, tension limit). Unused settings are zero. Radius is
zero outside the dome scene. Legacy MPM2 files omit the model word and
four snow settings; MPM1 files omit the whole header and use dry pour
defaults. Each of 720 frames contains
a uint32 count and a float32 (x, y, vx, vy) tuple per point in grid units
and frames. Array order preserves identity. The playback code builds a
height proxy for shading and draws sixteen grains per point from unrounded
simulation data packed at 1/64 display-cell precision. Instance byte 254
selects flat playback and 253 selects layered playback. The final word stores signed velocity at 1/1024 cell
per frame. No cache is needed for the default CA scene.

### Layered playback (V)

The viewer uses a stable material seed to distribute points across 16
back-to-front draw bins. The same seed gives a continuous projected
depth. Rear points sample up to 3.5 ticks earlier on their own 60 Hz
path, with fractional interpolation of position and shutter velocity.
The sample clamps at birth. The vertex shader offsets the projected
sheet, darkens distant grains and lowers the near side of the bed.
No new particles are emitted. The original 2D cache, collision times,
dust and light probes stay unchanged. This can leave a small timing
difference between the rear grains and the impact effects. Use flat
playback to inspect exact simulation positions. Neither mode requires
a camera setup or a separate bake.

### Falling stream

![Five seconds into the pour, original, shader only and revised source plus shader](docs/sand/mpm-stream.png)

Left to right, the original pour, the same cache under the shorter shutter,
and a new bake with individual releases. The original source repeated each
lateral sample four times, each visualized with nine splats. At zero
horizontal speed the clusters stayed together throughout free fall.
The new source distributes the same total over 350 frames, stratifies the
nozzle width and varies launch phases and velocities. Each frame retains
a mean velocity of (0, -0.8). The jets retain balanced opposing impulses.
The child splats also disperse a little with travel, with stretch capped
at 1.32. They remain visual samples of the same material point.

For a repeatable comparison, count points in 16 horizontal strips of
height 2 between grid Y=54 and 86. For each frame from 70 through 350,
divide the population standard deviation of the counts by their mean.
Averaged over frames, this fell from 0.237 to 0.132 on the default dry pour.
This measures variation along the falling stream, not real material accuracy.

### Studio illumination

In MPM mode the host deposits a quadratic footprint per material point
on a display-cell density grid. Two weighted samples on each side estimate
cover from above left and above right. The third instance word packs
spawn X (10 bits), spawn Y (8 bits), left cover (7 bits) and right cover
(7 bits), low to high. The shader interpolates cover using the light
direction. This also works when a paused frame reuses its instance data.

Both Studio modes use a shallow scattering approximation. The estimated
light path depends on distance to air, overhead material and key angle.
Blue decays fastest. Warm transmission is strongest on thin quartz edges.
A footprint filter softens contact shading on small grains. The model
is an artistic approximation with no measured absorption coefficients.

![Studio MPM close-up at five seconds with previous lighting on the left and new lighting on the right](docs/sand/mpm-light.png)

### Secondary motion in MPM playback

![Same MPM frame at five seconds, before (left) and after (right) adding dust and loose grains](docs/sand/mpm-impact.png)

Loading a clip also builds a CPU cache of loose disks and sparse optical
depth samples. A downward speed threshold crossing near the supported
surface triggers an impact. Loss of vertical kinetic energy over three
ticks controls its strength. Lateral acceleration near the surface can
release a rolling grain and a weaker puff. Sustained downhill motion
also sheds dust at speeds below the disk launch threshold. A low sheet settles first,
while finer particles drift for up to 172 ticks. Cohesion suppresses
both the event rate and optical density. The background and grain
shader sample the same field to veil the surface near impact. Each two-cell interval emits
at most once per tick. The disks use the Studio friction solver and a
filtered height profile for contact. Neither disks nor dust feed back
into the recorded material points. The cache format on disk is unchanged.

![Same trajectories at five seconds, previous shading on the left and finer grains with dust on the right](docs/sand/mpm-fines.png)

The sixteen visual grains replace nine per point, reducing the apparent
grain diameter and limiting coarse quartz highlights. This increases
vertex work while leaving the simulation grid and point count unchanged.

## Studio surface contacts and quartz (`-Studio`)

The bulk is a falling-sand cellular automaton. Each grid packet still
renders as 36 grains. There is no particle-to-grid stress or momentum
transfer as in MPM. Loose disks interact with each other and the bed,
but never push the bed back or contribute to its mass.

Each quarter tick uses three position-based contact iterations. Half-cell
bins cover the maximum disk diameter. Pair corrections separate equal
masses and limit tangential displacement with static and sliding friction.
For single grains (velocity byte 255), instance word four holds the faded
radius in 1/4096 cell units below bit 16 and rotation in turns/65536 above.

The shader assigns a persistent facet to each quartz grain and filters
its highlight using screen derivatives. Pause and press **L** to compare
light directions. Holding the light fixed should leave settled facets stable.

Design references were [GRAIN](https://github.com/SamG-Coder/grain-cuda-sand)
for contact friction and [Real-Time Glints](https://github.com/xavierchermain/real_time_glint)
for filtered reflections. This implementation uses a CPU disk solver
and a single-facet approximation, with no CUDA or OpenGL dependency.

## Studio landing and motion

![Landing detail at step 300, before and after](docs/sand/landing.png)

The left crop is 2d7ae58. The right crop uses the same simulation step,
camera and light. Compare the downward stream with the grains moving to
the right. In the app, run `-Studio -CloseUp`, pause with **Space** and
advance with **.** near the end of the pour.

The studio vertex shader estimates the last displacement from the
distance between the rendered center and the jittered target. If the
CPU closes a fraction `a` of the gap per tick, the remaining gap times
`a / (1 - a)` gives the displacement. Keep the jitter hash and `a = 0.35`
in sync with `SandSim::stepRange`. The shelf test in `sand_dynamics`
checks this estimate against actual simulated motion.

The estimate controls the spread of each 36-grain packet and the direction
of a short exposure. The exposure is an approximation using stretched
grain footprints. It has a small dead zone for position quantization,
keeping the settled surface sharp. Individual bouncing grains bypass it.

## Close-up lighting regression

![Column shading before and after filtering](docs/sand/column-lighting.png)

Left is e6a63a6, right is the filtered profile. Both crops start at
(1080, 320) in the 1920 × 1080 uncompressed studio close-up at step 300.
Look at the boundary between the lit and shaded grains below the stream.

The 128-cell view magnifies one column to 15 pixels. Integer lookups
in the slope and probe width made the light change in vertical strips.
Keep both the profile coordinates and the probe distances fractional.
The tabletop contact shadow uses the same cell-center convention. In
the background pass the distance field blends across air and sand, so
a binary material boundary cannot cut off a moving grain's shading.

To check for a recurrence, use `-Studio -CloseUp` and step through the
landing with **Space** and **.**. At 1920 × 1080, compare the mean absolute
horizontal brightness difference across every 15th pixel boundary with
the mean across all boundaries. Check several frames since real grain
edges can also land on the grid.

## Studio motion

| Step 220, close-up | Step 300, full view |
| --- | --- |
| ![Loose grains](docs/sand/studio-roll.png) | ![Feed sweep](docs/sand/studio-sweep.png) |

Use `-Studio` and press **C** to inspect the leading edge. The source
sweeps from the initial shoulder to the taller peak, then eases back.
Replaying with **R** reproduces the same feed. In `SandSim::pourStep`,
adjust the sweep distances and durations to change the deposition path.

Sliding packets keep their downslope direction and lose momentum on the
floor. Impacts and exposed slides spawn secondary grains (4096 live limit).
These collide with the supported bed and floor in four substeps per tick.
They fade or disappear when buried and do not add mass to the grid.
The velocity byte 255 marks these single-grain instances. Ordinary packets
still draw 36 grains. The studio dust plume stays low. Squaring the energy term
reduces dust from weak impacts.

## Earlier tabletop lighting study (c4c843c)

| Left key | Right key |
| --- | --- |
| ![Left key](docs/sand/studio-left.png) | ![Right key](docs/sand/studio-right.png) |

These earlier captures used the centered feed at step 300 (5 seconds). Toggle **L** without
advancing the simulation. Both images use the same camera, feed, grain
seeds and dust. The key moves across the pile and the projected shadow
should move to the opposite side of the floor.

### Grain scale

| Previous (63f349b) | Fine sand |
| --- | --- |
| ![Coarse](docs/sand/studio-coarse.png) | ![Fine](docs/sand/studio-left.png) |

Both views show step 300. The fine feed is narrower and falls faster, so the
two piles differ in mass. In studio mode the vertex shader draws 36 small
grains per simulated cell. The parent handles collisions for that packet.
The low bit of the occupancy byte marks sustained free fall. Sliding grains
keep a compact footprint while falling grains spread along their trajectory.
Keep `studioGrains` in `src/renderer.h` and the radial divisor in
`shaders/splat.hlsl` in sync. Rebuild the host before using this shader.

The tabletop is a 2D approximation. The scene starts with a single
protected row of wall cells. The supported column heights drive a slope
filter that widens below the crest and a soft shadow on the tabletop.
The visible fine texture is sampled in each grain's local coordinates.
The camera spans 224 × 126 cells, or 128 × 72 with **C**.

## Replaying the 2D desert

| First frame | Step 660 |
| --- | --- |
| ![Light from the left](docs/sand/dawn.png) | ![Light from the right](docs/sand/dusk.png) |

After rebuilding, run either sand launcher with `-Showcase`. The stream
feeds for 350 steps, then the particles already in flight continue to land.
The sun crosses the ridge over 720 steps. The shadow samples the supported
surface, so a falling stream should never cast a tall stationary stripe.

![Close-up of the stream at step 360](docs/sand/impact.png)

Add `-CloseUp -FixedLight` to `-Showcase` to reproduce this framing and
light. The view covers 560 × 315 cells from (345, 340) at the lower left.
The image uses step 360 with light offset (0, −0.28). These stills were
downsampled from 1920 × 1080 offscreen Vulkan renders of the C++ simulation
and both HLSL passes. Grain count and timing are independent of the camera.

* In `src/sand.cpp`, `grainSize` follows the radius hash in the splat
  shader. Keep these in sync when changing how far coarse grains travel.
* `SandSim::impact` requires 12 cells of fall before raising fines. The
  puff pool is capped at 512. The quarter-resolution dust field follows
  the six full grid planes and column heights in `SandFrame::build`.
* Press **Space** and tap **.** to inspect individual steps. Press **C**
  to check the same impact at both scales. **P** takes manual control of
  the stream and holds the current light. **R** replays the initial setup.

## Earlier comparisons

### Narrow stream (d0614ad)

![Narrow stream hitting the dune](docs/sand/narrow.png)

Run either sand launcher with `-Pour` after rebuilding. The source varies in
width and position at 60 simulation steps per second. Grains start without
sideways momentum and can slide after landing. The mouse brush is unchanged.

The sample above shows step 292 with a cropped view of the ridge and a
vertical light offset of −0.28. The older comparisons below predate the
narrow stream and the revised grain normals.

### Falling sand comparison (99a5c74)

Both renders use identical positions for 343,076 grains after 340 simulation
steps with one headless pour burst per step. These are 490×445 crops from
1280×720 SwiftShader Vulkan frames.

| Previous (2267e0e) | Updated stream |
| --- | --- |
| ![Previous pour](docs/sand/pour-before.png) | ![Current pour](docs/sand/pour-after.png) |

The smoothed render center trails the simulation cell during free fall.
That separation estimates fall speed, fading out wind ripples and reducing
the projected grain size in the stream. The atlas coordinates follow the
grain seed and spawn point. The dry height profile skips unsupported and
falling grains so the dust plume stays on the dune.

### Grain detail comparison (99a5c74)

Both crops show the same 570×480 pixels from the 1280×720 daylight frame.
Open either image at full size to inspect individual grains.

| Previous (2267e0e) | Updated dry sand |
| --- | --- |
| ![Previous grain detail](docs/sand/grains-before.png) | ![Current grain detail](docs/sand/grains-after.png) |

Dry grains use a seed-based draw order within a 12-cell vertical span.
Their outlines rotate with the particle. The contact shadow approximation
uses local occupancy, rim distance and atlas grooves. Direct light and
quartz highlights also respond to five neighboring cells. The vertex
shader weights each by its position along the light direction, lateral
overlap and relative draw depth. Pale quartz has a narrower highlight.

Rebuild with `./build.ps1` after pulling changes to the CPU atlas or draw
order. The shared atlas also affects underwater and heightfield tones.
The standalone regression test in `tests/sand_atlas.cpp` checks the tone
distribution before mip filtering.

### Slope lighting comparison (2267e0e)

The desert splat pass samples distance to air on both sides of a point
inside the pile. Probe spacing increases with depth to smooth out small
surface irregularities. The center sample estimates shelter in hollows.
This keeps isolated airborne grains out of the slope calculation.

The same 333,420-grain initial scene was rendered offscreen at 1280×720
with SwiftShader Vulkan and reduced to 640×360. The sky and grains share
the light direction in `shaders/desert_light.hlsli`. As the sun drops,
the direct light warms while the sky fill keeps the shaded face cool.
Windward ripple normals tilt with the material texture.

| Default daylight | Low sun (S, Y −0.70) | From right (D, X +0.72) |
| --- | --- | --- |
| ![Daylight](docs/sand/after.png) | ![Low sun](docs/sand/low.png) | ![Right light](docs/sand/right.png) |

[Earlier slope lighting at 76a6873](docs/sand/before.png)

### References

1. **Desert grains are frosted/matte** — wind-polished quartz, uniform in size,
   softer specular than beach sand.
   Source: https://www.microscopeworld.com/blog/sand-under-a-microscope-what-it-really-looks-like/
   Applied: frosted groove shading, rarer/dimmer glints, low per-grain contrast,
   sparse dark/pale/feldspar-tint grains by particle seed.

2. **Dune anatomy** — long gentle windward (stoss) slope with wind ripples,
   sharp crest, steep lee slip face where grains avalanche down.
   Sources: https://en.wikipedia.org/wiki/Dune
            https://www.planetary.org/articles/0219-sand-waves-in-the-desert
   Applied: asymmetric dune profile in `src/sand.cpp` (stoss + ripples left,
   steep slip face right), ripple banding + ripple normal perturbation in shader.

3. **Egyptian ergs**: windward side carries a darker coarse lag layer, lee side
   is fresher/lighter loose sand; giant ripples occur in Ghard Abu Moharik.
   Source: https://www.mdpi.com/2076-3263/10/3/101
   Applied: windward darkening + coarser dark grains, slip-face brightening
   with grain-flow tongues elongated downslope.

4. **Sand colors** are warm yellow-brown ranges (golden sand to brown),
   e.g. #C2B280, #E1BC6D, #9B8B64 (search results: figma.com/colors/sand,
   schemecolor.com/yellow-sand). Applied as golden surface / rich-brown
   interior palette in linear space.

5. **Crest streaming**: sand saltates over the crest and streams downwind.
   Applied as a lee-side blowing-sand streak band above the crest.

6. **Sampled palette from a reference photo** (Wikimedia Commons,
   "Sand dune in the desert, Sahara Desert, Egypt.jpg", 1280px thumb downloaded
   to `captures/ref_egypt.jpg`): lit face sRGB #B39169 (linear 0.459,0.289,0.142),
   shadow face #A78559 (linear 0.394,0.239,0.099), crest highlight #CCB28D
   (linear 0.612,0.453,0.272). Desert splat/base palette now uses these linear
   values scaled x1.15 for shader lighting (deep 0.45,0.27,0.11 / surf 0.53,0.33,0.16).
   The photo is sepia-toned with no sky, so sky colors were kept from before.
   Iter35 measured output (SS 3580x1958, `captures/iter35_desert.png`): lit
   stoss face (1400,1300)-(1800,1500) = #B58F68 (181,143,104) vs ref lit
   #B39169 (179,145,105) - within 2 counts/channel; second-pile slip face
   = #A78768 (167,135,104) vs ref shadow #A78559 (167,133,89) - R/G exact,
   B +15. Achieved by heightfield slope face-shading in the splat pass
   (wide 40-cell slope window) plus a small blue lift in the desert palette.
   Iter36: column face-shading replaced by surface-band shading (70-cell
   band from the distance field + crest ridge shadow), removing the vertical
   curtain below the crest. Surface-band measured: lit #BB936E (187,147,110),
   main slip #A27E5E (162,126,94), second slip #AA8564 (170,133,100) - within
   ~8 counts of the reference lit/shadow pair. Also fixed a Vulkan parity bug:
   dxc SPIR-V emits the atlas texture and sampler as separate descriptors, so
   the sampler was colliding with the UBO at binding 0 and the atlas sampled
   near-black (VK sand was a uniform 0.575x darker). Sampler moved to
   register(s4)/binding 4 (sampled-image at 3); DX/VK interiors now match
   exactly (desert 181,143,103 both; underwater 91,118,115/116).
   Iter37: atlas divisor 64->96 with stronger groove/normal contrast and
   wider per-grain splat radius variance (0.65+0.95*hash); pour growth gained
   multi-scale wind wander (16S/7S/2.5S sine octaves) plus gust lobes for a
   less clean crest silhouette. Final measured: interior (181,143,103)
   both APIs, surface band lit (184,144,108), slip (161,125,93)/(167,130,97)
   vs ref lit (179,145,105) / shadow (167,133,89).
   Iter38: splat atlas sampling switched from bilinearly interpolated adv
   coords to the per-grain adv coords (i.adv), unifying grain scale between
   floor and travelled dune grains; atlas albedo contrast softened so relief
   comes mainly from normals. Final measured: interior (181,142,103) DX /
   (181,143,104) VK, surface band lit (182,142,106), slip (160,124,92)/
   (166,130,97); underwater interior (99,127,123) on both APIs.
   Iter39: new `05_heightfield3d.hlsl` replaces the side-view cross-section
   with a perspective raymarched 3D heightfield built from the sim column
   tops (wide-smoothed, meandering crest, depth taper), per-pixel atlas
   normals, slope sun shading and a crest shadow march. Splats auto-disable
   for this shader (host `heightfieldMode`). Measured: lit face
   (182,150,120) DX / (182,151,120) VK vs ref (179,145,105); crest shadow
   (156,137,119)/(156,138,120) vs ref (167,133,89). Side-by-side:
   `captures/compare_ref3d.png`. Known flaws: small scallop teeth remain on
   the crest silhouette, framing is a distant cone rather than the
   reference's close crest diagonal, atlas grains read as fine scales in
   the foreground macro.
   Iter41 (05_heightfield3d close framing): sun/ambient raised for the close
   oblique camera (amb x1.25, sun x1.30, sky-ambient blue reduced), a
   wind-blown plume added along the crest (surface band + silhouette glow
   from the closest ray approach, streaks animated by iTime), and close-range
   atlas blotches suppressed with a distance-based mip bias
   (SampleBias, bias 2.0 at the foreground fading to 0 by ~1000 cells) plus
   reduced micro-normal perturbation. Measured: west face (176,142,103) DX /
   (176,142,104) VK, east shadow face (159,130,97) both APIs - within ~8
   counts of the reference pair (179,145,105)/(167,133,89). Remaining flaws:
   soft camouflage-like atlas mottling persists in the shadow-face macro,
   the plume is a faint veil rather than blowing streams, and sky still
   occupies the top corners.
   Iter42: crest plume strengthened (wider band, stronger lee lean/streaks,
   higher alpha on surface and silhouette), atlas albedo contrast and
   micro-normal faded by ray distance in the foreground (on top of the mip
   bias), camera pitched down (target y 175->110, FOV 0.50->0.42) so the
   peaks fill the frame with sky only in the top corners. Measured: west
   (175,141,103), east shadow (158,130,99), identical on DX12/Vulkan -
   within ~9 counts of the reference pair. Remaining flaws: shadow-face
   macro is now a soft blur with faint mottling rather than visible grains,
   the plume reads as pale haze patches rather than sand streams, and the
   main peak tip touches the top frame edge.
   Iter43: foreground grain relief restored via micro-normal perturbation
   (0.10->0.22, distance fade floor 0.15->0.55) while albedo stays
   mip-biased/blotch-suppressed; plume streaks reworked into directional
   lee streams (wind-axis stretched noise advected along +x/+z, lee-side
   only via a signed crest-distance fade, alpha softened after a first pass
   read as white paint stripes). Measured: west (175,141,103), east shadow
   (157,129,97), identical on DX12/Vulkan. Remaining flaws: shadow macro
   relief is still soft/faint rather than distinct grains, plume streaks
   remain pale patches rather than fine sand streams, main peak tip is
   cropped by the top frame edge.
   Iter44: camera pulled back (ro z -520->-660, target y 110->140) so the
   main peak sits inside the frame; atlas grain scale finer (divisor
   96->64) with stronger foreground micro-normal (0.22->0.30, fade floor
   0.55->0.65); plume streaks thinner and more numerous (wind-axis noise
   frequencies doubled, smoothstep core narrowed, per-streak alpha lowered
   to 0.38 surface / 0.5 silhouette). Measured: west (176,143,108), east
   shadow (167,138,106), identical on DX12/Vulkan - within ~3 counts of
   ref lit (179,145,105); shadow R exact, B +17. Remaining flaws:
   shadow-face macro relief is fine but soft (no distinct rounded grains),
   plume dashes are still somewhat patchy white, sky remains in the top
   corners.
   Iter45: camera pulled back and pitched down (final
   ro(500,420,-780) target(-40,80,350), FOV 0.42->0.38, march range
   2800->4200) so the main peak sits inside the
   frame with sky only in the top corners; atlas grain finer (divisor
   64->48) with stronger micro-normal (components x1.9, factor 0.30, fade
   floor 0.75) while mip bias is retained at a lower cap (1.2); plume
   streaks doubled in frequency, narrowed cores, per-streak alpha lowered
   (0.30 surface / 0.42 silhouette). Measured: west (171,141,109), shadow
   sample (183,151,117) DX / (181,150,116) VK at the new framing (the
   sample point now falls on the brighter upper shadow face; parities
   identical). Remaining flaws: shadow macro relief is fine sandpaper-like
   texture, not distinct rounded grains; plume dashes are still pale
   patches; sky remains in the top corners.
   Iter46: foreground micro-normal raised further (atlas components x2.6,
   factor 0.30->0.42, fade floor 0.85, divisor 48->40) with mip-bias cap
   lowered (2.0->1.2) so close grains stay sharp without albedo blotches;
   plume streaks doubled again in frequency with narrower cores and lower
   per-streak alpha (0.24 surface / 0.34 silhouette); camera pulled back
   (ro z -660->-780->-860 combined, final ro(500,420,-860)
   target(-40,70,350), FOV 0.38->0.36, march range 4200). Measured: west
   (175,141,103) both APIs vs ref lit (179,145,105); the shadow sample
   point now falls on the brighter upper face (188,155,121)/
   (185,153,120). Remaining flaws: macro relief is fine woven texture
   rather than distinct rounded grains, plume dashes are faint, sky
   remains in the top corners, and the main peak tip just touches the
   top frame edge.
   Iter47: micro-normal perturbation is now geometry-anchored (surface
   tangent frame T=normalize(cross(z,n)), B=cross(n,T)) with atlas normal
   components x2.6 at factor 0.30 and no distance fade in the foreground
   (albedo keeps mip-bias suppression, cap 1.2); atlas divisor 48->32 for
   finer grains. Plume streaks thinner/more numerous (wind-axis frequencies
   0.16/0.85->0.45/2.6 and 0.38/1.6->0.95/4.5, narrow cores, lee band
   tightened to 22 cells, per-streak alpha 0.30 surface / 0.38 silhouette
   after an intermediate pass read as white paint). Camera pulled back
   (ro(500,420,-950) target(-40,90,350)) so the main peak sits inside the
   frame. Measured: west (176,147,116) both APIs vs ref lit (179,145,105);
   shadow sample (188,156,123)/(185,154,122) lands on the brighter upper
   face at this framing. Remaining flaws: macro relief is fine woven
   texture rather than distinct rounded grains, plume is faint thin
   dashes, sky band remains above the far horizon.
   Iter49: foreground domes enlarged and strengthened (atlas divisor
   32->64->96 across iters 47-49; tangent-frame components x2.6, factor
   0.30->0.34, distance boost 2.1x at the foreground; groove-AO dome
   definition up close via domeNear, albedo tone still mip-bias faded).
   Plume streaks thinner/more numerous (wind-axis frequencies up to
   1.2/7.0 and 2.6/12, narrow cores, lee band 12 cells) at lower
   per-streak alpha (0.18 surface / 0.22 silhouette). Camera pulled back
   (ro(540,430,-1250) target(-40,31,350), FOV 0.32) so the main peak sits
   inside the frame. Measured: west (180,154,126) DX / (179,153,126) VK
   vs ref lit (179,145,105); the shadow sample point now falls on the
   bright foreground slope (212,177,142) both APIs. Remaining flaws:
   macro relief is woven bump texture rather than distinct rounded
   grains, plume dashes are faint, sky band remains above the horizon.
   Iter50: close-range domes enlarged further (atlas divisor 96->128,
   tangent-frame components x2.6 at factor 0.38 with foreground boost
   2.4x, groove-AO dome definition (0.62+0.74*g) up close) with albedo
   mip-bias suppression retained; plume streaks thinner/more numerous
   again (wind-axis frequencies up to 1.9/11 and 4.2/20, narrow cores,
   lee band 10 cells, per-streak alpha 0.15 surface / 0.20 silhouette);
   camera reframed slightly telephoto (FOV 0.34->0.32->0.31 across
   iters 48-50, final ro(540,430,-1250) target(-40,31,350)) so the crest
   diagonal fills the frame with the main peak inside. Measured: west
   (185,157,128) DX / (182,155,127) VK vs ref lit (179,145,105); shadow
   sample falls on the bright foreground slope (214,178,142)/
   (212,177,142). Remaining flaws: macro relief is woven bump texture
   rather than distinct rounded grains, plume dashes are faint, sky
   band remains above the far horizon.
   Iter51: foreground texture rebuilt around geometry-anchored analytic
   Voronoi domes in world xz (cell ~2.2 cells, tangent-frame tilt, groove
   shadow between domes, slight per-grain tone), replacing the atlas-normal
   perturbation (atlas now only supplies mip-bias-suppressed albedo tone).
   A first pass at 3.0-cell domes read as pebble pavement and was tuned
   down (2.2 cells, tilt 0.60, groove 0.15). Plume reshaped into a
   continuous thin lee stream just below the crest (tightened band,
   continuous wind-axis streak field, moderate alpha). Camera reframed
   (ro(520,480,-1250) target(-40,-40,350), FOV 0.38) along the crest
   diagonal with the main peak inside frame; a distant western massif
   ridge was added to the heightfield to fill the top-left sky.
   Measured: west (169,146,122) both APIs vs ref lit (179,145,105);
   foreground sample (213,177,142)/(214,178,142). Remaining flaws:
   macro domes are uniform Voronoi bumps rather than natural grains,
   plume is a faint continuous veil, sky band remains above the horizon.
   Iter52: Voronoi dome regularity broken with domain warp (value-noise
   offset of the cell coordinates), per-grain hash height/tilt variation
   (domeH 0.55+0.9*idh), a second finer dome scale (0.9 cells at low
   weight), and irregular groove widths (edge threshold modulated by
   noise). Plume streaks strengthened and made thinner/more numerous
   (wind-axis frequencies up to 0.9/3.5 and 3.0/10, continuous field,
   surface alpha cap 0.24 / silhouette 0.28). Measured: west
   (169,146,122) (DX) / (169,147,122) (VK) vs ref lit (179,145,105);
   foreground sample (214,178,142) both APIs. Remaining flaws: macro
   domes are still a recognizable Voronoi pattern (now irregular in
   size/height), plume dashes remain faint, sky band remains above the
   far horizon.
   Iter53: Voronoi dome regularity broken further - domain warp
   (lower-frequency, larger amplitude) plus per-grain hash height/tilt
   variation (0.45+1.3*idh) and irregular groove widths; a first attempt
   at smoothly varying dome scale via position-dependent division folded
   the domain into streak artifacts and was reverted to a fixed 2.2-cell
   pitch with warp. Plume strengthened into continuous thin lee streams
   just below the crest (continuous wind-axis streak field, moderate
   alpha 0.30 surface / 0.36 silhouette). Camera reframed telephoto
   (FOV 0.38->0.36->0.31 across iters 48-53, final ro(540,430,-1250)
   target(-40,31,350) march range 4200) with the main peak inside frame.
   Measured: west (166,143,120) both APIs vs ref lit (179,145,105);
   foreground sample (206,172,139)/(205,172,139). Remaining flaws:
   macro domes vary in size/height but remain a recognizable clustered
   pebble pattern, plume is a faint continuous veil, sky band remains
   above the far horizon.
   Iter54: foreground domes gained per-grain tone variation and rare dark
   mineral grains (hash-based darkening for didh>0.9) with irregular
   groove widths; plume strengthened with a bright crest core and wider
   silhouette glow (continuous thin lee streams just below the crest);
   camera reframed (ro(520,480,-1380) target(-40,-90,350), FOV 0.34) and
   a distant western massif ridge added to the heightfield so the crest
   diagonal and far ridge fill the frame with the main peak inside.
   Measured: west (178,153,129) DX / (178,154,129) VK vs ref lit
   (179,145,105); front-slope sample (205,171,137)/(206,171,137).
   Remaining flaws: macro domes are still a recognizable clustered
   pattern (now irregular in size/height/tone), plume is a bright crest
   line plus faint streaks rather than flowing sand streams, and a sky
   band remains above the far horizon.
   Iter55: Voronoi dome regularity broken with multi-scale elliptical
   grain clusters - two dominant scales (2.2 and 3.6 cells) blended by a
   smooth regional mask, per-grain elliptical squash/rotation from the
   grain hash, per-grain height variation (0.45+1.3*idh), irregular
   groove widths, plus the existing fine scale; an intermediate attempt
   at smoothly varying dome scale via position-dependent division folded
   the domain into streak artifacts and was reverted. Plume reshaped into
   continuous thin lee streams just below the crest (asymmetric lee band,
   continuous wind-axis streak field, moderate alpha). Camera reframed
   (final ro(520,480,-1380) target(-40,-30,350), FOV 0.32) so the crest
   diagonal fills the frame with the
   main peak inside. Measured: west (171,148,125) both APIs vs ref lit
   (179,145,105); foreground sample (208,176,144)/(207,176,144).
   Remaining flaws: macro domes vary in size/height but remain a
   recognizable clustered pattern, plume is a faint bright crest line
   with thin streaks, sky band remains above the far horizon.
   Iter56: heightfield geometry itself displaced by per-grain domes
   (~4.5-cell Voronoi pitch, per-grain heights 0.5+1.1*hash, amplitude
   ~0.55 cells) so close-range grains have true silhouettes/grooves in
   the raymarch and normals (eps 1.8), with the shading-only dome tilt
   reduced to 0.45 to avoid double-counting; march density increased
   (340 steps, step 3+t*0.007). Plume strengthened into continuous thin
   lee streams just below the crest (asymmetric lee band, continuous
   wind-axis streaks, surface alpha cap 0.44 / silhouette 0.52). Camera
   reframed lower/closer along the crest (ro(520,480,-1380)
   target(-40,-70,350), FOV 0.32) with the main peak inside frame.
   Measured: west (175,151,127) both APIs vs ref lit (179,145,105);
   front-slope sample (205,172,139)/(204,171,139). Remaining flaws:
   geometry domes read as uniform pebble bumps in the macro (distinct
   silhouettes, but still a regular pattern), plume is a bright crest
   line with faint streaks, sky band remains above the far horizon.
   Iter57: uniform geometry-dome pitch replaced with multi-scale jittered
   elliptical domes in the heightfield itself - two dominant scales (4.5
   and 8.0 cells) blended by a smooth regional mask, per-grain elliptical
   squash/rotation and height variation from the grain hash, irregular
   groove widths; shading domes retained at lower weight. Plume reshaped
   into continuous thin lee streams just below the crest (asymmetric lee
   band, continuous wind-axis streak field, moderate alpha). Camera
   reframed lower/closer along the crest (final ro(520,465,-1550)
   target(-40,-140,350), FOV 0.37, after pitch corrections to keep the
   peak inside frame).
   Measured: west (194,166,138) both APIs at the new framing (sample
   point on the brighter upper west face) vs ref lit (179,145,105);
   front-slope sample (206,171,137) both APIs. Remaining flaws: macro
   domes vary in size/height but remain a recognizable clustered
   pattern, plume is a bright crest line with faint streaks, sky band
   remains above the far horizon.
   Iter58: geometry domes enlarged (pitches 4.5/8.0 -> 6.0/11.0 cells,
   displacement amplitude 0.55 -> 0.85 cells) with stronger groove
   shadowing (0.28 -> 0.36); plume streaks thinner/more numerous again
   (wind-axis frequencies up to 3.2/16 and 11/42, narrower cores,
   per-streak alpha 0.40 surface / 0.52 silhouette with streak contrast
   raised). Camera lowered/closer along the crest (ro(520,445,-1420)
   target(-40,-130,350), FOV 0.39) so the crest diagonal fills the frame
   with the main peak inside. Measured: west (184,157,131) DX /
   (184,158,131) VK vs ref lit (179,145,105); front-slope sample
   (202,167,133)/(200,166,132). Remaining flaws: macro domes are larger
   distinct bumps but still a clustered pebble pattern, plume streaks
   remain faint dashes below a bright crest line, sky band remains
   above the far horizon.
   Iter59: geometry domes enlarged further (pitches 6.0/11.0 cells,
   displacement amplitude 0.85 cells) with per-grain dome sharpness
   variation (profile exponent 0.7+0.9*frac(hash)) alongside the
   multi-scale elliptical squash/rotation and irregular groove widths;
   plume streaks thinner/more numerous again (wind-axis frequencies up
   to 4.2/22 and 16/64, narrow cores, lee band 10 cells, per-streak
   alpha 0.34 surface / 0.45 silhouette with taller above-crest falloff
   and wider silhouette glow). Camera reframed lower/closer along the
   crest (final ro(520,465,-1550) target(-40,-190,350), FOV 0.42) so
   the crest diagonal fills the frame with the main peak inside.
   Measured: west (196,166,137) DX / (195,166,136) VK vs ref lit
   (179,145,105) - brighter at this framing; front-slope sample
   (202,167,133)/(203,168,133). Remaining flaws: macro domes are larger
   distinct bumps but still a clustered pebble pattern, plume is a
   bright crest line with faint thin streaks below it, sky band
   remains above the far horizon.
   Iter48: foreground shadow-face texture rebuilt around per-grain domes -
   tangent-frame normal relief boosted at close range (domeBoost 1.7x at
   the foreground fading by ~950 cells, components x2.6, factor 0.30) with
   groove-AO dome definition up close (domeNear) while albedo tone stays
   mip-bias suppressed; atlas divisor 32->64 so domes are larger. Plume
   streaks thinner/more numerous again (wind-axis 0.45/2.6 and 0.95/4.5 ->
   0.75/4.2 and 1.6/7.0, narrower cores, lee band 22->16 cells, per-streak
   alpha 0.20 surface / 0.28 silhouette). Camera pulled back
   (ro(520,425,-1080) target(-40,65,350), FOV 0.34) so the main peak sits
   inside the frame. Measured: west (176,148,119) both APIs vs ref lit
   (179,145,105); the shadow sample point now falls on the brighter
   foreground slope (198,165,132)/(196,163,131). Remaining flaws: macro
   relief is fine woven dome texture rather than distinct rounded grains,
   plume dashes are faint, sky band remains above the far horizon.
   Iter40: crest profile smoothing widened (second pass at +/-7 cells),
   shadow march switched to a soft occlusion test against an extra-wide
   smoothed profile (no speckled light leaks), and the camera moved to a
   close oblique crest framing (SE of the crest, looking NW along it).
   Crest teeth are gone; both peaks and the saddle now read diagonally.
   Measured at the new framing: west face (139,112,84) and east shadow face
   (123,101,78), identical on DX12/Vulkan - darker than the reference pair
   (179,145,105)/(167,133,89) because both visible faces are largely in
   crest shadow from this side. Remaining flaws: atlas texture shows as
   soft camouflage blotches in the close shadow-face macro, sky still
   occupies the top corners, and there is no blowing-sand crest plume.

## Known compromises

- Voronoi grain detail is in grid space: flowing sand will show some swimming.
  Production version should advect grain coordinates with the sim velocity.
- CA repose in grid units is steeper (~45 deg) than real sand (~34 deg).
- Heavy-mineral laminae are faked from depth contours, not transported.
