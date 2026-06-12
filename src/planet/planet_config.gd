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

@export_group("LOD")
@export var chunk_resolution: int = 32        # quads per chunk edge
@export var max_lod_depth: int = 9            # quadtree depth below each cube face
                                              # depth 9 -> ~0.6 m vertex spacing:
                                              # resolves the rock/boulder octaves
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

## Cloud deck stack: each entry is a CloudPresets type name plus optional
## per-layer overrides (any shader knob, "inner"/"outer"). Author new mixes
## in scenes/cloud_lab.tscn first.
var cloud_layers: Array = [
	{"type": "overcast"},
	{"type": "cirrus", "coverage": 0.42},
]


var gm: float:
	get:
		return surface_gravity * radius * radius

var atmo_radius: float:
	get:
		return radius + atmo_height
