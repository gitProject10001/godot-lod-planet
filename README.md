# Solis: Surface to Orbit

A seamless planet-to-space demo built with Godot 4.6 — procedural LOD
planet (quadtree cube-sphere), droplet hydraulic erosion (real sediment
transport sim, baked offline) with flow-driven streams and vegetation,
rivers/lakes/ocean, raymarched volumetric clouds, physically based
Rayleigh/Mie/ozone atmosphere, and a spaceship that flies from a coastal
valley into orbit with no loading screens or mode switches.

Every texture, mesh and UI element is generated in code; the only data
file is the baked erosion patch. Rebake it (e.g. after changing the
terrain seed) with:

```powershell
..\godot\Godot_v4.6.3-stable_win64_console.exe --headless --path . --script tools/bake_erosion.gd -- --grid=512 --droplets=500000
```

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the full design.

## Run

```powershell
# from this folder (Windows)
..\godot\Godot_v4.6.3-stable_win64.exe --path .
```

Or open the folder in the Godot 4.6 editor and press F5.

## Mission

1. Destroy the 10 patrol drones (8 low over the valley, 2 in high orbit).
2. When the area is clear, burn for the **orbital beacon** at 3.2 km — the
   air thins out around 1.6 km and you'll feel the handling go Newtonian.

## Controls

| Input | Action |
|---|---|
| Mouse | Pitch / yaw (click to capture, ESC to release) |
| **CTRL + mouse** | Free-look around the ship (eases back on release) |
| Q / E | Roll |
| A / D | Hard yaw |
| W / S | Throttle up / down |
| X | Cut throttle |
| SHIFT | Boost |
| SPACE | Retro-brake (kills velocity — also your deorbit burn) |
| G | Space drive — high-velocity cruise (only in vacuum); auto-slows near a body. Fly to the moon (~50 km out). |
| LMB | Fire cannons |
| T | Flight assist ↔ drift (Newtonian rotation) |
| R | Respawn when destroyed |
| TAB (hold) | Controls / help overlay |

Flight notes: in atmosphere the ship banks like a plane (velocity follows
the nose, drag caps your speed). As air density falls the same model fades
into pure Newtonian flight — to reach orbit, pitch over after launch and
boost until your horizontal speed passes the orbital velocity readout
(~230 m/s near the surface).

## Editing the planet in the Inspector

The planet is data-driven through saved resources, so you can tune it without
touching code:

- Open `scenes/main.tscn`. The editor shows a live planet preview (the
  `EditorPreview` node builds the real `Planet`; it deletes itself at runtime).
- Select **Main** (or **EditorPreview**) → the `planet_config` slot points at
  `res://data/default_planet.tres`. Double-click it to edit in the Inspector:
  radius, gravity, atmosphere, sun, LOD depth, seed, etc.
- **Terrain noise**: `planet_config → noise` is a `TerrainNoiseSet`
  (`res://data/default_terrain_noise.tres`) — 13 `FastNoiseLite` layers, each
  with a live preview thumbnail. ⚠ See `src/planet/terrain_noise_set.gd` for the
  two spike-bug danger knobs (domain-warp fold limit; rock layer must stay FBM);
  verify edits in the terrain lab (`scenes/lab.tscn`) stage by stage.
- **Clouds**: `planet_config → cloud_layers` is an array of `CloudLayer`
  resources (`res://data/clouds/*.tres`). Add/remove decks, tune coverage,
  altitude, density, streak, profile. Author live in `scenes/cloud_lab.tscn`
  and press **C** to save the current dials as a `.tres`.
- **Surface scatter**: `planet_config → scatter` is a `ScatterSettings`
  (`res://data/default_scatter.tres`) — grass / rock / boulder ground cover.
  Per type: density, min LOD depth, size range, colour, optional mesh override.
  Scatter is generated per terrain chunk near the camera (visual only, no
  collision) and auto-thins in VR.
- After changing any value, click the **Rebuild preview** button on the
  `EditorPreview` node to see it. Leave `planet_config` empty to fall back to
  code defaults. Regenerate the default assets from code with
  `--script tools/export_default_resources.gd`.

## VR (Quest 3, PCVR)

Connect the headset via Quest Link / Air Link (or Steam Link) with the
Meta OpenXR runtime active, then launch the game normally. You'll see
`[vr] OpenXR initialised — VR cockpit active` in the console and find
yourself seated in the cockpit with free head-look; the ship is flown
with mouse/keyboard exactly as on flat screen, and the HUD appears on a
panel above the dash. Without a headset (or with `-- --no-vr`) the game
runs flat as always. Comfort note: it's smooth cockpit motion — start
with gentle flying if you're sensitive to vection.

## Dev probes (verification rig)

The game can drive and screenshot itself:

```powershell
..\godot\Godot_v4.6.3-stable_win64_console.exe --path . -- --probe=ascent --frames=120,900,2400 --out=dev_shots/asc
```

Probes: `surface`, `map`, `clouds`, `space`, `overview`, `combat`,
`ascent` (autopilot to orbit, prints telemetry), `killtest` (combat chain
self-test). Extra flags: `--disable=clouds,atmosphere,...`, `--quit-sec=N`.

## Project layout

```
src/core/      main assembly, floating origin, game state, dev probe
src/planet/    config, height-field generator, quadtree chunk, threaded
               mesher, planet node (terrain + ocean + clouds + atmosphere)
src/ship/      flight model + chase/free-look camera
src/combat/    projectile pool (MultiMesh), drones, explosions, beacon
src/ui/        procedural HUD
shaders/       terrain, ocean, clouds, atmosphere (extinction + inscatter),
               starfield sky
tools/         standalone stress/repro scripts used during development
```
