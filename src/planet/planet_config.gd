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
## Baked global displacement field (equirect CraterField .res) for this body.
## Empty -> the default crater bake (CraterField.RUNTIME_PATH). Lets a second
## moon load a DIFFERENT field (e.g. one baked from a height-map image).
@export var crater_field_path: String = ""
## Grey airless-rock shading (no grass/forest/snow/sand biomes).
@export var rocky_world: bool = false
## Metres of relief spanning the dark-mare -> bright-highland tone ramp on a
## rocky_world. 0 = tone from procedural noise only. Set it (≈ the body's relief
## half-span) when relief is realistically shallow, so tone tracks elevation
## instead of noise blotches out-shouting the craters.
@export var regolith_height_tone: float = 0.0
## Equirect map of the body's LOW-frequency (basin) relief, used for regolith
## tone instead of vertex height. Needed when crater relief is exaggerated
## enough to swamp the basin signal in the height itself. Empty = off.
@export var mare_map_path: String = ""
## Scales regolith albedo (1.0 = the original bright grey). Lower it toward the
## real Moon's very dark surface so a sunlit airless body stops clipping to white
## — overexposure flattens relief and washes out maria regardless of the terrain.
@export var regolith_albedo: float = 1.0
## Photographic surface detail (grain/height + matching normal, baked by
## tools/bake_regolith_tex.gd). Empty = the procedural noise detail. When set,
## the shader's anti-tiling path turns on, since a photo repeats visibly where
## noise does not.
@export var detail_tex_path: String = ""
@export var detail_normal_tex_path: String = ""
## Tectonic relief: orogenic belts, ridged mountain ranges, rivers & lakes.
## Off for impact-dominated bodies (moons) so craters — not ranges — define
## the surface. The planet keeps this on.
@export var tectonic: bool = true
## Scales the large-scale regional relief (continental undulation + hills).
## A small moon needs this low (≈0.2) or its relief dwarfs its radius and the
## body looks lumpy/egg-shaped instead of round.
@export var relief_scale: float = 1.0
## Gas giant: no heightfield terrain. The body `radius` is the gas "surface"
## (gravity/atmosphere/proximity); the gas is rendered as a deep volumetric
## banded cloud envelope you fly INTO, and the only solid thing is a small
## `nucleus_radius` core (collision). The air thickens as you descend.
@export var is_gas_giant: bool = false
@export var nucleus_radius: float = 0.0      # solid core radius (gas giants)

@export_group("Ring")
## Equatorial asteroid ring (Saturn-like). 0 = none. Radii are metres from the
## body centre; you can fly through real asteroid instances streamed in this band.
@export var ring_inner: float = 0.0
@export var ring_outer: float = 0.0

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
@export var split_factor: float = 3.4         # split when camera < size * factor
                                              # (higher = finer mesh held farther +
                                              # scatter draws farther; FPS-headroom dial)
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


## A SECOND moon, same dimensions as the first, but its surface displacement
## comes from a baked HEIGHT-MAP IMAGE (assets/moon2_height.png -> equirect
## field via tools/bake_moon2_field.gd) instead of the procedural crater bake.
static func make_moon2() -> PlanetConfig:
	var c := make_moon()                     # same radius/gravity/LOD/toggles
	c.terrain_seed = 6280                    # different detail-octave grain
	c.crater_field_path = "res://data/moon2_field.res"
	# The height map IS the surface: at realistic amplitude (~±10 m) the
	# generator's synthetic continental swell at relief_scale 0.2 (~40 m) would
	# drown it, and the map's own basins already supply the large-scale shape.
	c.relief_scale = 0.03
	# Maria come from the baked BASIN band, not vertex height: the crater boost
	# makes height a poor basin/highland discriminator.
	c.mare_map_path = "res://data/moon2_mare.res"
	c.regolith_albedo = 0.42        # stop the sunlit face clipping to white
	c.detail_tex_path = "res://data/moon2_regolith.res"
	c.detail_normal_tex_path = "res://data/moon2_regolith_n.res"
	return c


## A Saturn-like GAS GIANT: a huge banded volumetric gas envelope you fly into,
## a small solid nucleus you can crash into, and an equatorial asteroid ring.
static func make_gas_giant() -> PlanetConfig:
	var c := PlanetConfig.new()
	c.radius = 26000.0           # gas "surface" radius (gravity/atmo/proximity)
	c.terrain_seed = 7777
	c.surface_gravity = 26.0     # massive: pulls you in
	c.is_gas_giant = true
	c.nucleus_radius = 3200.0    # the only solid (collision)
	c.has_ocean = false
	c.has_atmosphere = false     # the gas (clouds) IS the body; a Rayleigh shell
	                             # on top just hazes it blue-white
	c.has_clouds = true          # the gas itself (deep volumetric deck)
	c.has_scatter = false
	c.tectonic = false
	c.rocky_world = true         # nucleus shading
	c.atmo_height = 4500.0       # soft gas haze / limb above the cloud-tops
	c.rayleigh_scale_height = 1200.0
	c.mie_scale_height = 600.0
	c.sun_intensity = 32.0
	c.ring_inner = c.radius * 1.35
	c.ring_outer = c.radius * 2.30

	# The gas = ONE thick, dense, strongly-banded volumetric deck spanning from
	# just above the nucleus to the cloud-tops (rendered in clouds.gdshader's
	# gas-giant mode). inner/outer are offsets from `radius`.
	var gas := CloudLayer.new()
	gas.type_name = "gas"
	gas.inner = c.nucleus_radius - c.radius + 500.0   # shell_inner ≈ nucleus+500
	gas.outer = 900.0                                  # shell_outer just above radius
	gas.coverage = 0.97
	gas.density_scale = 0.05
	gas.cell_freq = 0.0003
	gas.weather_strength = 1.0
	gas.cell_strength = 0.12      # gas, not cumulus puffs
	gas.detail_strength = 0.7
	gas.streak = 1.0
	gas.profile = Vector4(0.0, 0.05, 0.95, 1.0)   # gas fills the whole shell
	gas.light_absorb = 1.0
	c.cloud_layers = [gas]
	return c


var gm: float:
	get:
		return surface_gravity * radius * radius

var atmo_radius: float:
	get:
		return radius + atmo_height
