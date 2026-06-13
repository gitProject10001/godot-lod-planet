@tool
class_name CloudLayer
extends Resource
## One cloud deck as an editable asset: a recipe over the generalized cloud
## shader (shaders/clouds.gdshader). Stack several on PlanetConfig.cloud_layers
## (e.g. an overcast low deck + a cirrus high deck). Author live in the cloud
## lab (scenes/cloud_lab.tscn), press C to save the current dials to a .tres.
## CloudPresets holds the named real-world genera as code defaults.

@export var type_name: String = "cumulus"  # label only (shell name / preset)
@export_group("Altitude (m above sea level)")
@export var inner: float = 650.0
@export var outer: float = 1080.0
@export_group("Shape")
@export_range(0.0, 1.0) var coverage: float = 0.52
@export var density_scale: float = 0.020
@export var cell_freq: float = 0.00052
@export_range(0.0, 1.0) var weather_strength: float = 1.0
@export_range(0.0, 1.0) var cell_strength: float = 1.0
@export_range(0.0, 2.0) var detail_strength: float = 1.0
@export var streak: float = 1.0             # along-wind anisotropy (cirrus >> 1)
@export var profile: Vector4 = Vector4(0.012, 0.075, 0.34, 0.96)  # vertical shape
@export var light_absorb: float = 1.0


## Push this layer's parameters into a cloud ShaderMaterial.
func apply_to(mat: ShaderMaterial, planet_radius: float) -> void:
	mat.set_shader_parameter("shell_inner", planet_radius + inner)
	mat.set_shader_parameter("shell_outer", planet_radius + outer)
	mat.set_shader_parameter("coverage", coverage)
	mat.set_shader_parameter("density_scale", density_scale)
	mat.set_shader_parameter("cell_freq", cell_freq)
	mat.set_shader_parameter("weather_strength", weather_strength)
	mat.set_shader_parameter("cell_strength", cell_strength)
	mat.set_shader_parameter("detail_strength", detail_strength)
	mat.set_shader_parameter("streak", streak)
	mat.set_shader_parameter("profile", profile)
	mat.set_shader_parameter("light_absorb", light_absorb)
