# CC0 geometry studies

* [Kenney Castle Kit 2.0](https://kenney.nl/assets/castle-kit), tower-square-arch.glb from
  [snapshot and CC0 notice](https://github.com/Evolis-Work/kenney-castle-kit/blob/83e2f3c1cb8e88cac430f7098006d8c5ae36f126/License.txt).
  arch.glb is the original. gallery.gltf has four nodes sharing arch.bin.
  ShaderLab expands them to 1,232 triangles. Floor, ceiling and back wall are local.
* [Poly Haven Marble Bust 01](https://polyhaven.com/a/marble_bust_01)
  ([CC0 license](https://polyhaven.com/license)). source.gltf and bust.bin are
  the original descriptor and geometry. bust.gltf uses 17,456 triangles.
  Both scenes use local materials and lights. Source textures are omitted.

From the repository root with the Release renderer built:

    python tools/fetch_cc0.py
    ./tools/benchmark_pixel_history.ps1 -Scenes cc0_gallery,cc0_bust -Frames 6 -Reference 32

The fetcher verifies cached or downloaded sources against SHA-256 before
regenerating derived files. Edit copies of the scene JSON alongside the originals.
Compare temporal/pixel_comparison.json per scene. Test runs use 8 spp.
Increase -Reference for lower reference noise. The three runs share a per-scene in-memory BVH snapshot by default. Use -RebuildScene in benchmark_pixel_history.ps1 for a cold comparison.
Process time includes import and compilation. Output interval includes file writes.


## Combined interior shot

`cc0_portrait.json` places the same bust at twice its source scale in the
gallery, using portrait.gltf and bust.bin. The pedestal, lighting, materials,
camera and animation are local. Regenerate the transformed node with fetch_cc0.py.

    ./tools/render_sequence.ps1 -Scene cc0_portrait -Width 1280 -Height 720 -Frames 48 -Samples 16 -Seed 43 -TemporalPixels -PrimaryMotion -Exr -OidnGuides

See [the renderer guide](../../../docs/generic-renderer.md) for paired tests.

## Outdoor CC0 scenes

Geometry and source colors by Kay Lousberg, distributed under CC0 1.0.

* [KayKit City Builder Bits 1.0 and license](https://github.com/KayKit-Game-Assets/KayKit-City-Builder-Bits-1.0/blob/63976910ca04d16f0fc531b9c614244be8128713/LICENSE.txt)
  supplies building_A/C/E, streetlight, car_taxi and citybits_texture.png.
* [KayKit Medieval Hexagon Pack 1.0 and license](https://github.com/KayKit-Game-Assets/KayKit-Medieval-Hexagon-Pack-1.0/blob/84fa4e91af6a88989be7c99e0891cede11f2ca38/LICENSE.txt)
  supplies tree_single_A/B and hexagons_medieval.png.

The generated outdoors/ glTFs are standalone. To rebuild from pinned upstream
sources use Python with trimesh 5.2.5, numpy, scipy, Pillow and curl on PATH,
then run python tools/make_outdoors.py from the repository root. Downloads are
cached in build/kaykit. Rebuilding overwrites the three generated scene JSONs
and material meshes. Each face samples its UV centroid and uses a limited
palette. Window trim and glazing are approximations, with opaque reflective
taxi windows. Instances are baked in world space. The forest adds GPU wind
to tree crowns and the understory. Set wind.enabled to false for static geometry.

tools/outdoor_detail.py adds locally generated textured geometry through
the GLB importer. The forest uses crossed alpha-cutout foliage cards and
the road uses a repeating 2 m asphalt tile with normal and roughness maps.
Keep the generated .rgba files alongside their meshes. The original KayKit
tree crowns and buildings still use the face palette.
