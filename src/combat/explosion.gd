class_name Explosion
extends Node3D
## One-shot explosion: particle burst + light flash + expanding shock shell.
## Spawn with Explosion.spawn(parent, world_pos, scale); frees itself.

var _age := 0.0
var _scale := 1.0
var _light: OmniLight3D
var _shell: MeshInstance3D
var _shell_mat: StandardMaterial3D


static func spawn(parent: Node, world_pos: Vector3, scale_mult: float) -> void:
	var e := Explosion.new()
	e._scale = scale_mult
	parent.add_child(e)
	e.global_position = world_pos


func _ready() -> void:
	var parts := GPUParticles3D.new()
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = 0.6 * _scale
	pm.direction = Vector3.ZERO
	pm.spread = 180.0
	pm.initial_velocity_min = 9.0 * _scale
	pm.initial_velocity_max = 26.0 * _scale
	pm.gravity = Vector3.ZERO
	pm.damping_min = 6.0
	pm.damping_max = 12.0
	pm.scale_min = 0.5 * _scale
	pm.scale_max = 1.4 * _scale
	var grad := Gradient.new()
	grad.add_point(0.35, Color(1.0, 0.55, 0.12, 0.9))
	grad.add_point(0.75, Color(0.55, 0.12, 0.04, 0.5))
	grad.set_color(0, Color(1.0, 0.95, 0.75, 1.0))
	grad.set_color(3, Color(0.08, 0.04, 0.03, 0.0))
	var gt := GradientTexture1D.new()
	gt.gradient = grad
	pm.color_ramp = gt
	parts.process_material = pm
	parts.amount = int(70 * _scale)
	parts.lifetime = 1.1
	parts.one_shot = true
	parts.explosiveness = 0.97
	parts.local_coords = true   # survive floating-origin shifts mid-burst
	parts.emitting = true
	var quad := QuadMesh.new()
	quad.size = Vector2(0.8, 0.8)
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	mat.vertex_color_use_as_albedo = true
	mat.emission_enabled = true
	mat.emission = Color(1.0, 0.6, 0.25)
	mat.emission_energy_multiplier = 3.0
	quad.material = mat
	parts.draw_pass_1 = quad
	add_child(parts)

	_light = OmniLight3D.new()
	_light.light_color = Color(1.0, 0.65, 0.3)
	_light.light_energy = 24.0 * _scale
	_light.omni_range = 60.0 * _scale
	_light.shadow_enabled = false
	add_child(_light)

	_shell_mat = StandardMaterial3D.new()
	_shell_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_shell_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_shell_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	_shell_mat.albedo_color = Color(1.0, 0.7, 0.35, 0.55)
	_shell_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var sphere := SphereMesh.new()
	sphere.radius = 1.0
	sphere.height = 2.0
	_shell = MeshInstance3D.new()
	_shell.mesh = sphere
	_shell.material_override = _shell_mat
	add_child(_shell)


func _process(dt: float) -> void:
	_age += dt
	var k := _age / 0.5
	_shell.scale = Vector3.ONE * (1.0 + 26.0 * _scale * minf(k, 1.0))
	_shell_mat.albedo_color.a = maxf(0.55 * (1.0 - k), 0.0)
	_light.light_energy = maxf(24.0 * _scale * (1.0 - _age / 0.45), 0.0)
	if _age > 2.2:
		queue_free()
