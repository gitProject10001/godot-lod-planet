@tool
class_name PlanetConfig
extends Resource
## All tunables for one planet. Everything that defines the look and physics
## of a world lives here so multiple planets can later share the same systems.

@export_group("Geometry")
@export var radius: float = 6000.0            # sea level radius, metres
@export var max_mountain_height: float = 430.0
@export var ocean_floor_depth: float = 260.0  # max depth below sea level
@export var terrain_seed: int = 1337

@export_group("World type")
## Toggle whole subsystems so one config can describe a lush planet or a
## bare rocky moon. (Dev-probe --disable also gates these.)
@export var has_ocean: bool = true
@export var has_atmosphere: bool = true
@export var has_clouds: bool = true
@export var has_scatter: bool = true
## Impact craters (bowl + raised rim), 0 = none. Moons crank this up.
@export var crater_strength: float = 0.0
## Grey airless-rock shading (no grass/forest/snow/sand biomes).
@export var rocky_world: bool = false
## Tectonic relief: orogenic belts, ridged mountain ranges, rivers & lakes.
## Off for impact-dominated bodies (moons) so craters — not ranges — define
## the surface. The planet keeps this on.
@export var tectonic: bool = true
## Scales the large-scale regional relief (continental undulation + hills).
## A small moon needs this low (≈0.2) or its relief dwarfs its radius and the
## body looks lumpy/egg-shaped instead of round.
@export var relief_scale: float = 1.0

@export_group("Terrain noise")
## Editable noise stack (each layer is a FastNoiseLite with a live preview).
## Leave null and the generator builds TerrainNoiseSet.make_default(seed).
## ⚠ See terrain_noise_set.gd for the spike-bug danger knobs.
@export var noise: TerrainNoiseSet

@export_group("LOD")
@export var chunk_resolution: int = 32        # quads per chunk edge
@export var max_lod_depth: int = 10           # quadtree depth below each cube face
                                              # depth 10 -> ~0.29 m vertex spacing
                                              # for on-foot ground quality
@export var split_factor: float = 2.6         # split when camera < size * factor
@export var max_parallel_builds: int = 6

@export_group("Gravity")
@export var surface_gravity: float = 12.0     # m/s^2 at sea level

@export_group("Atmosphere")
@export var atmo_height: float = 1600.0       # top of atmosphere above sea level
@export var rayleigh_scale_height: float = 320.0
@export var mie_scale_height: float = 160.0
@export var sun_intensity: float = 50.0

@export_group("Clouds")
@export var cloud_inner: float = 650.0        # shell above sea level
@export var cloud_outer: float = 1080.0
@export var cloud_coverage: float = 0.52

## Cloud deck stack as editable CloudLayer resources. Leave empty and the
## planet uses the default overcast + cirrus sky (CloudPresets.default_layers).
## Author decks in scenes/cloud_lab.tscn and save them as .tres.
@export var cloud_layers: Array[CloudLayer] = []

@export_group("Surface scatter")
## Grass / rock / boulder ground cover. Null → ScatterSettings.make_default().
@export var scatter: ScatterSettings


## A bare, heavily cratered rocky moon — same systems, different config.
static func make_moon() -> PlanetConfig:
	var c := PlanetConfig.new()
	c.radius = 1800.0
	c.max_mountain_height = 160.0
	c.ocean_floor_depth = 0.0
	c.terrain_seed = 5150
	c.surface_gravity = 3.6
	c.max_lod_depth = 9
	c.has_ocean = false
	c.has_atmosphere = false
	c.has_clouds = false
	c.has_scatter = false
	c.crater_strength = 1.0
	c.rocky_world = true
	c.tectonic = false       # impact-dominated: no mountain ranges or rivers
	c.relief_scale = 0.2     # gentle regional undulation so the body reads round
	c.cloud_layers = []
	return c


var gm: float:
	get:
		return surface_gravity * radius * radius

var atmo_radius: float:
	get:
		return radius + atmo_height
