# Solis — Seamless Planet-to-Space Architecture (Godot 4.6)

This document is the architectural plan for the playable demo in this repo,
organized around the five design questions: rendering architecture &
precision, visuals, atmosphere, physics integration, and performance. Every
decision described here is implemented and verified in the code.

---

## 1. Architecture: planet rendering & floating-point precision

### Quadtree cube-sphere (chosen) vs. the alternatives

| Approach | Verdict | Why |
|---|---|---|
| **Quadtree cube-sphere (chunked LOD)** | **Chosen** | Uniform-ish triangle density at every altitude, trivially frustum-culled per chunk, chunk = natural unit for async generation, collision, and streaming. The industry default for planet renderers (Outerra, Star Citizen, KSP2-likes). |
| Spherical clipmaps | Rejected | Beautiful for a *single* viewer near a surface, but awkward across the surface-to-orbit range: the clipmap ring layout assumes a mostly-horizontal viewer and needs special-casing as you leave the surface. Quadtrees handle "see the whole sphere" and "see 1 m detail" with one mechanism. |
| Compute-shader terrain (GPU heightfield displacement) | Deferred | The right *optimization* later (move `ChunkMesher` to a compute dispatch), but it doesn't change the architecture: you still want the quadtree for culling/collision/streaming. CPU meshing on worker threads is fast enough for this scale and keeps the height function readable in one place. |

**Implementation** (`src/planet/`):

- Six cube faces, each the root of a quadtree (`TerrainChunk`). A chunk
  splits when `camera_distance < chunk_size × split_factor` (2.6, with ×1.2
  merge hysteresis and ×1.45 trim margin so decisions never oscillate).
  Max depth 9 → ~0.6 m vertex spacing on a 6 km-radius planet: enough to
  mesh the analytic rock/boulder octaves (13 m and 4.2 m wavelengths) the
  height function adds on land. That is how "1 m detail" works at planetary
  scale — you don't bake it (a global 1 m grid of even this small planet is
  ~450 M cells; Earth would be 5×10¹⁴), you synthesize it in the height
  function and let the LOD mesh it only where the camera is.
- `ChunkMesher` builds 33×33-vertex patches **on WorkerThreadPool threads**:
  positions from the height function, normals by central differences over a
  one-sample border ring (lighting is continuous across chunk seams), and a
  **skirt** (border ring extruded toward the planet centre) so neighbouring
  chunks at different LOD never show cracks. No stitching tables needed.
- The LOD driver only swaps visibility when all four children are READY, so
  there are never holes during refinement; merges are instant because parent
  meshes are retained while their subtree is alive.
- **Critical engine lesson (Godot 4.6):** every `WorkerThreadPool` task is
  polled with `is_task_completed()` and reclaimed with
  `wait_for_task_completion()` on the main thread. Fire-and-forget tasks
  that `call_deferred` back into the tree intermittently corrupt memory
  (access violations mid-run and at teardown). The poll-and-wait pattern in
  `planet.gd::_poll_builds()` is both the fix and better thread hygiene:
  workers touch only pure data (`ChunkMesher.build_into` + a holder array).

### The height function is the single source of truth

`TerrainGenerator.height_at(dir)` is a pure function of a unit direction.
The mesher (threads), ship ground collision, projectile impact tests, spawn
placement and drone anchoring all call the same function, so they can never
disagree. Because border samples just normalize back onto the sphere, chunk
edges automatically match across cube-face boundaries — no special seam
handling anywhere.

### Floating-point precision: floating origin + 64-bit bookkeeping

Float32 positions get visibly imprecise beyond ~10⁵ m. The fix
(`src/core/floating_origin.gd`):

- Everything dynamic lives under one `Universe` node. When the ship drifts
  more than 8 km from the world origin, every direct child of `Universe` is
  translated by `-ship_position` in one physics tick (before integration,
  `process_physics_priority = -100`). Rendering and physics therefore always
  operate within ~±30 km of the origin → sub-millimetre precision.
- The accumulated offset is tracked in **three separate GDScript floats
  (64-bit)**, not a `Vector3` (float32 in standard builds), so the absolute
  position in the star system never degrades — this is the upgrade path to
  multiple planets and interplanetary distances.
- Systems that cache world-space positions subscribe to `origin_shifted`
  (the projectile pool offsets its bolt positions; everything else is
  either a `Universe` child or derives positions fresh each tick).
- Terrain chunks are children of the Planet node with vertices in
  planet-local coordinates, so a shift moves one node transform — chunk
  data is never touched. Shaders use `NODE_POSITION_WORLD` as the planet
  centre, so they are origin-shift-transparent too.

**Custom analytic physics instead of RigidBody3D.** At planetary scale the
physics engine buys little: terrain collision is a heightfield lookup
(`length(local_pos)` vs `height_at(dir)`), gravity is `GM/r²`, and bolts are
segment-sphere tests. Integrating manually (semi-implicit Euler on plain
`Node3D`s) gives exact control, no broadphase cost, and zero interaction
problems with origin rebasing. If walk-on-planet gameplay is added later,
generate Jolt trimesh shapes only for max-depth chunks within ~200 m.

### GDScript vs C# vs GDExtension

Everything is GDScript: zero build toolchain, runs from a fresh clone, and
the hot path (chunk meshing) is threaded and dominated by native
`FastNoiseLite` calls anyway (~20–40 ms per chunk on a worker thread).
When you outgrow it, the seams are already cut: `ChunkMesher.build()` takes
a params dictionary and returns packed arrays — port exactly that function
to GDExtension (or a compute shader) and nothing else changes.

---

## 2. Visuals: "fluffy" terrain & clouds workflow

**Terrain look** = layered noise sculpting + altitude/slope/latitude
shading, no textures:

- **Continents**: domain-warped 5-octave fBm → coastline shapes that aren't
  blobby, plus a gentle interior plateau. **Mountains**: ridged
  multifractal (4 octaves, low gain → connected ridgelines, not needle
  chaos), gathered along **orogenic belts** — a domain-warped ridged
  low-frequency field — so ranges form elongated arcs rising from foothill
  uplands the way collision zones do, instead of cones scattered anywhere
  inland.
- **Erosion approximation** (planet-wide): two `|fBm| ≈ 0` channel networks
  at different scales are *incised* into the mountain mass — deeper where
  the terrain is higher (like water does) — producing connected dendritic
  valley systems with sharp interfluves; hill noise is damped inside the
  valleys (sediment fill) so floors read flat. This covers the whole globe
  for ~2 extra noise calls.
- **Real droplet hydraulic erosion** (gameplay region): a 6 km patch around
  the spawn site is eroded offline by `tools/bake_erosion.gd` — 500 k
  droplets run *sequentially* on a 512² heightfield so each one sees the
  carving of all previous ones (that reinforcement is what grows connected
  dendritic networks instead of isolated scratches). The classic model:
  inertia-blended downhill motion, sediment capacity ∝ slope·speed·water,
  erode under capacity / deposit over it, evaporation — **interleaved with
  thermal erosion** (any slope steeper than the 36° angle of repose sheds
  material to its steepest lower neighbour): hydraulic carves, thermal
  relaxes spikes into talus aprons, a second hydraulic pass re-cuts
  channels through the relaxed material. Three stability caps
  matter on terrain with pre-existing canyons (speed, capacity, and a
  per-cell deepening floor with honest sediment accounting) — without them
  the deepen→steepen→erode-more feedback runs away unboundedly.
  The bake stores a **height delta** (added inside `height_at`, so every
  LOD, collision and spawn query agrees) plus **flow / deposit / erosion
  maps**. Flow is normalized against the *mean* accumulation (normalizing
  against the max marks half the map as river), then dilated 3×3 so rivers
  survive bilinear sampling; the height function also incises a real
  channel along strong flow lines (−flow²·9 m) and damps the metre-scale
  octaves inside streambeds, so rivers read in geometry as well as shading.
  The droplet sim runs with detail octaves disabled (smooth macro surface).
  All of it lives in `data/erosion_patch.res`; rebake with
  `godot --headless --path . --script tools/bake_erosion.gd -- --grid=512 --droplets=500000`.
- **Erosion-driven shading** is most of the photorealism: the terrain
  shader samples the baked maps (same exponential-map projection the baker
  and height function use, so shading and geometry always line up) and
  places turquoise stream water in high-flow lines (whitewater on steep
  reaches), wet darkening on the banks, lush saturated growth on sediment
  deposits and stripped rock where material was removed. The albedo follows
  the water's causal history instead of generic height/slope rules — which
  is exactly what eyes read as "real terrain".
- **Rivers/lakes**: thin channels and basin masks carved *below sea level*
  so the single ocean sphere fills them — rivers, fjords and inland lakes
  with zero extra water meshes.
- The terrain shader (`shaders/terrain.gdshader`) colours by height, slope,
  latitude and a seamless 3-D macro noise (beach ribbon, grass→forest,
  rock on slopes, snow by altitude/latitude), with a custom `light()` that
  masks the sun past the terminator (a `DirectionalLight3D` has no concept
  of the planet's own shadow) and warms it at low sun angles.

**Clouds: raymarched volumetric shell** (`shaders/clouds.gdshader`) — not
SDFs, not mesh instancing. Imposter/instanced clouds break exactly when this
game shines (flying *through* the layer and seeing it from orbit); a
spherical-shell raymarch handles both with one code path:

- Density = three gated scales, mirroring real cloud physics:
  1. **planetary weather** — latitude bands domain-warped into fronts and
     swirls (what you see from orbit),
  2. **mesoscale cellular clustering** (inverted-Worley) — cumulus cells
     with clear gaps,
  3. **per-cloud shape** — seamless 3-D fBm with a vertical profile: crisp
     flat condensation base, billowy top, edge erosion that strengthens
     with height (solid bases, wispy crowns).
- Lighting: 5-step march toward the sun with Beer's law + a powder term,
  dual-lobe Henyey-Greenstein phase (forward silver lining + soft
  backscatter), day mask and warm terminator tint.
- Quality tricks that matter: interleaved-gradient-noise jitter on the ray
  start (kills banding at 40 steps), early-out below 1.5 % transmittance,
  analytic shell-interval clipping (and clipping against the solid planet,
  since the ocean writes no depth), scene-depth clamp so mountains occlude
  clouds correctly, distance fade into the haze.
- Textures are generated at startup in code (`NoiseTexture3D`, seamless) —
  the repo ships zero binary assets.

The same recipe (shell + 3-D noise + light march) is the standard upgrade
path to multi-layer weather, cloud shadows (sample the density along the
sun ray in the terrain shader) and storm systems.

---

## 3. Atmosphere: dynamic Rayleigh/Mie scattering by altitude

`shaders/atmosphere*.gdshader` implement single-scattering raymarching on an
inverted shell mesh (`cull_front`, depth test off, manual scene-depth clamp),
in **two passes with different blend modes**, ordered by `render_priority`
(ocean < clouds < extinction < inscatter):

1. **Extinction pass** (`blend_mul`): multiplies the framebuffer by
   per-channel `exp(-τ)` along each pixel's air path
   (τ = Rayleigh + Mie + ozone). This is what makes distant terrain fade
   into haze, dims and reddens the sun disc at the horizon, and tints
   everything physically — per wavelength, which a single alpha blend
   cannot do.
2. **Inscatter pass** (`blend_add`): 24 samples along the view ray; at each,
   a 6-sample march toward the sun gives the transmittance of incoming
   light; Rayleigh and Mie contributions are accumulated with their phase
   functions (Rayleigh `(1+μ²)`, Mie Henyey-Greenstein g = 0.76) and an
   analytic planet-shadow test (no inscatter where the sun is below the
   local horizon → the night side stays dark and the terminator glows).

**Why it transitions "for free":** density is `exp(-h/H)` sampled along the
actual camera ray against the actual shell geometry. On the ground, rays
exit through the whole column → blue sky dome, hazy horizon. At 1 km, less
air above → the zenith darkens and stars appear (correct for a thin
atmosphere). In orbit, rays graze the shell → thin bright limb around a
dark sky. There is no altitude blend, no state machine — the camera just
moves through the medium.

Tuning notes encoded in the defaults:

- Earth's β rescaled to a compressed scale height (H = 320 m) gives brutal
  ground-level haze (the optical depth per horizontal metre is ~26× Earth).
  The shipped values use reduced β with a brighter `sun_intensity` —
  same sky colour, sane visibility. This is *the* key knob pair for any
  small-planet atmosphere.
- Ozone absorbs in an **elevated band** (tent profile peaking at 35 % of
  the atmosphere height), like the real stratospheric layer. Tying it to
  the ground-level density profile strips green from horizontal paths and
  tints the whole world magenta (we hit exactly this and fixed it).
- The custom `light()` masks in the gameplay lighting; gameplay-facing
  density for the flight model comes from the same exponential
  (`Planet.air_density_at`), so physics and visuals agree about where the
  atmosphere "is".

---

## 4. Integration: one flight model, no mode switch

The node structure (built in code by `src/core/main.gd`):

```
Main
├── Sun (DirectionalLight3D)            — orientation only, never rebased
├── WorldEnvironment                    — star sky, filmic tonemap, glow
├── FloatingOrigin                      — rebases Universe children
├── Universe (Node3D)                   ← the only "shiftable" container
│   ├── Planet        (terrain quadtree, ocean, clouds, 2× atmosphere shells)
│   ├── Ship          (custom integrator, weapons)
│   ├── ShipCamera    (chase + CTRL free-look)
│   ├── Bolts (ProjectilePool, one MultiMesh)
│   ├── Drone × N     (scripted orbits, return fire)
│   └── Beacon        (objective)
└── CanvasLayer → HUD (pure _draw, no assets)
```

**The seamless transition is a property of the math, not a blend.** The ship
has exactly one integrator (`ship.gd::_integrate`); every "atmospheric"
behaviour is a term scaled by local air density `ρ = exp(-h/H)`:

- quadratic drag `-ρ·k·|v|·v` → terminal velocity low, orbital speed
  impossible in thick air; vanishes smoothly to Newtonian coasting,
- arcade "lift": the velocity direction chases the nose at a rate ∝ ρ —
  banking, plane-like turns at sea level that fade into drift-and-thrust
  vector flight as you climb,
- rotation authority: with assist on, angular rates track input; with
  assist off (T), inputs are torques and only air (ρ again) damps the spin.

Because ρ is continuous, there is no edge to feel: combat works identically
at 200 m between mountain walls and at 3 km in vacuum — only the handling
character shifts. Gravity is always the same `GM/r²` central force, so
orbits emerge naturally (the ascent autoprobe reaches >v_orbit and coasts).

The ship knows the planet only through three queries — `gravity_at()`,
`air_density_at()`, `height_at()/surface_normal()` — so any number of
planets (or none) can plug in without touching the controller.

---

## 5. Performance: the must-haves for surface→orbit

Measured on the dev machine (RTX 3070, i7-12700F): 60 fps vsync-locked at
1920×1080 in the heaviest views; initial chunk build-out streams in over
~2–4 s in the background without hitches.

The techniques that actually carry the frame, in priority order:

1. **Async chunk generation with LOD hysteresis.** Never mesh on the main
   thread; cap in-flight builds (6); dispatch nearest-first; split/merge
   thresholds must have a dead zone and a **stable distance metric** —
   we hit a thrash loop (build→trim→rebuild forever, hundreds of mesh
   allocations/s) because the LOD centre moved after build. Pin it at
   creation.
2. **Skirts instead of stitching.** Crack-free LOD borders with zero
   neighbour bookkeeping and no extra draw calls.
3. **Raymarch budgets + early-outs.** Fixed step counts (clouds 40 / light
   5, inscatter 24×6, extinction 16), transmittance early-exit, analytic
   interval clipping before any marching, IGN jitter instead of more steps.
   The atmosphere/cloud cost is *per pixel covered*, so from orbit (whole
   disc) budgets matter more than on the ground.
4. **One MultiMesh for all projectiles** — bolt count never touches node
   count or draw calls; pool with swap-remove, `visible_instance_count`.
5. **Collision only where it matters**: analytic heightfield response for
   the ship, segment tests for bolts, nothing else collides. No physics
   broadphase at all.
6. **Frustum culling per chunk for free** (each chunk is its own
   MeshInstance3D with a tight AABB); shells use `cull_front` so they
   render from inside and outside without double-draw.
7. **Trim distant subtrees** (memory + scene-tree size): merging frees
   grandchildren, keeping the live chunk count bounded (~150–400).
8. **Almost zero imported assets**: all textures are runtime
   `NoiseTexture2D/3D` (generated async on startup), the HUD is `_draw`
   calls, the ship is primitive meshes; the only data file is the ~5 MB
   baked erosion patch — the project cold-boots to gameplay in ~2 s.
9. **Lighting that sells it cheaply**: AgX tonemap, SSAO with
   `ssao_light_affect` (terrain ambient is shader-side, so AO must touch
   direct light), 2.6 km 4-split shadows, distance-faded triplanar detail
   normals (micro detail near, calm far — no sparkle).

Future headroom, in the order I'd spend it: move `ChunkMesher` to a compute
shader or GDExtension; render clouds at half resolution with depth-aware
upscale; cloud shadow term in the terrain shader; precomputed atmosphere
LUTs (Bruneton) if multiple-scattering quality is wanted.

---

## Verification harness (how this was tested without a pilot)

`src/core/dev_probe.gd` + `--` user args turn the game into its own test
rig — `Godot ... -- --probe=<name> --frames=a,b,c --out=prefix`:

| Probe | What it proves |
|---|---|
| `surface`, `map`, `clouds`, `space`, `overview` | Each altitude regime renders correctly (screenshots saved to `dev_shots/`) |
| `ascent` | Autopilot gravity-turn from the pad to >orbital velocity; prints telemetry (`alt/speed/v_orbit/air`) — the actual seamlessness proof |
| `killtest` | Deterministic weapons→hit→damage→kill→objective chain (prints PASS) |
| `--disable=<feature,…>` | Bisect switches (atmosphere, clouds, terrain, ocean, drones, hud, trail, parallel, shipsim) used to isolate the WorkerThreadPool crash and the magenta-ozone bug |
| `--quit-sec=N` | Soak runs; headless 45 s full-game runs exit 0 |
