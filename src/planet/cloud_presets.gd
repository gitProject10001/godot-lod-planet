@tool
class_name CloudPresets
extends RefCounted
## Real-world cloud genera as PARAMETER PRESETS over the one generalized
## cloud shader (shaders/clouds.gdshader). A "type" is just a recipe:
## coverage, cell clustering, detail erosion, wind-streak anisotropy,
## vertical profile and optical density. Tune interactively in
## scenes/cloud_lab.tscn, then ship the numbers here.
##
## Altitudes are metres above sea level, scaled to this planet's 1.6 km
## atmosphere (real-world bands quoted for reference).

const PRESETS := {
	# Puffy fair-weather heaps, flat bases, billowy tops (real: <2 km).
	"cumulus": {
		"inner": 650.0, "outer": 1080.0,
		"coverage": 0.52, "density_scale": 0.020,
		"cell_freq": 0.00052, "weather_strength": 1.0,
		"cell_strength": 1.0, "detail_strength": 1.0,
		"streak": 1.0, "profile": Vector4(0.012, 0.075, 0.34, 0.96),
		"light_absorb": 1.0,
	},
	# Lumpy near-continuous low sheet (real: <2 km).
	"stratocumulus": {
		"inner": 600.0, "outer": 900.0,
		"coverage": 0.80, "density_scale": 0.016,
		"cell_freq": 0.0011, "weather_strength": 0.7,
		"cell_strength": 0.85, "detail_strength": 0.7,
		"streak": 1.0, "profile": Vector4(0.02, 0.12, 0.55, 0.95),
		"light_absorb": 0.9,
	},
	# Featureless grey veil (real: <2 km).
	"stratus": {
		"inner": 550.0, "outer": 780.0,
		"coverage": 0.96, "density_scale": 0.011,
		"cell_freq": 0.0008, "weather_strength": 0.3,
		"cell_strength": 0.15, "detail_strength": 0.3,
		"streak": 1.3, "profile": Vector4(0.05, 0.25, 0.60, 0.95),
		"light_absorb": 0.8,
	},
	# Field of small puffs in ranks (real: 2-7 km).
	"altocumulus": {
		"inner": 1000.0, "outer": 1180.0,
		"coverage": 0.55, "density_scale": 0.009,
		"cell_freq": 0.0021, "weather_strength": 0.8,
		"cell_strength": 1.0, "detail_strength": 0.45,
		"streak": 1.0, "profile": Vector4(0.05, 0.20, 0.50, 0.95),
		"light_absorb": 0.7,
	},
	# Dense broken overcast deck 窶・user-authored in the cloud lab
	# (2026-06-11, "nearly perfect"): heavy soft cumulus masses with
	# strong edge erosion, barely any cell gating.
	"overcast": {
		"inner": 650.0, "outer": 1080.0,
		"coverage": 0.93, "density_scale": 0.060,
		"cell_freq": 0.00052, "weather_strength": 1.0,
		"cell_strength": 0.10, "detail_strength": 2.0,
		"streak": 1.0, "profile": Vector4(0.012, 0.075, 0.34, 0.96),
		"light_absorb": 1.0,
	},
	# Wispy ice streaks combed by the wind (real: >7 km).
	"cirrus": {
		"inner": 1260.0, "outer": 1430.0,
		"coverage": 0.50, "density_scale": 0.0042,
		"cell_freq": 0.0004, "weather_strength": 0.6,
		"cell_strength": 0.0, "detail_strength": 0.55,
		"streak": 7.0, "profile": Vector4(0.0, 0.35, 0.45, 1.0),
		"light_absorb": 0.35,
	},
}

const ORDER := ["cumulus", "stratocumulus", "stratus", "altocumulus", "cirrus", "overcast"]


static func get_preset(type_name: String) -> Dictionary:
	return PRESETS.get(type_name, PRESETS["cumulus"]).duplicate()


## Build a CloudLayer resource from a named genus (optionally overriding some
## fields). Used for the runtime fallback deck and by the cloud lab.
static func to_resource(type_name: String, overrides: Dictionary = {}) -> CloudLayer:
	var p := get_preset(type_name)
	for k in overrides:
		p[k] = overrides[k]
	var cl := CloudLayer.new()
	cl.type_name = type_name
	cl.inner = p.inner
	cl.outer = p.outer
	cl.coverage = p.coverage
	cl.density_scale = p.density_scale
	cl.cell_freq = p.cell_freq
	cl.weather_strength = p.weather_strength
	cl.cell_strength = p.cell_strength
	cl.detail_strength = p.detail_strength
	cl.streak = p.streak
	cl.profile = p.profile
	cl.light_absorb = p.light_absorb
	return cl


## The default two-deck sky (overcast low + thin cirrus high) as resources —
## the runtime fallback when PlanetConfig.cloud_layers is empty.
static func default_layers() -> Array[CloudLayer]:
	return [to_resource("overcast"), to_resource("cirrus", {"coverage": 0.42})]


## Apply a preset (plus optional per-layer overrides) to a cloud material.
static func apply(mat: ShaderMaterial, type_name: String, planet_radius: float,
		overrides: Dictionary = {}) -> void:
	var p := get_preset(type_name)
	for k in overrides:
		if k != "type":
			p[k] = overrides[k]
	mat.set_shader_parameter("shell_inner", planet_radius + p.inner)
	mat.set_shader_parameter("shell_outer", planet_radius + p.outer)
	for k in p:
		if k == "inner" or k == "outer":
			continue
		mat.set_shader_parameter(k, p[k])
