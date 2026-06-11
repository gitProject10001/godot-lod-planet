class_name Beacon
extends Node3D
## Orbital beacon: the "fly to orbit" objective marker. Pulses, spins and
## completes the demo when the player flies within capture range.

const CAPTURE_RANGE := 180.0

var ship: Ship
var _ring: MeshInstance3D
var _core: MeshInstance3D
var _done := false


func _ready() -> void:
	var core_mat := StandardMaterial3D.new()
	core_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	core_mat.emission_enabled = true
	core_mat.emission = Color(0.35, 0.95, 1.0)
	core_mat.emission_energy_multiplier = 5.0
	core_mat.albedo_color = Color(0.5, 0.95, 1.0)
	var octa := SphereMesh.new()
	octa.radius = 7.0
	octa.height = 14.0
	octa.radial_segments = 4
	octa.rings = 2
	_core = MeshInstance3D.new()
	_core.mesh = octa
	_core.material_override = core_mat
	add_child(_core)

	var ring_mat := core_mat.duplicate()
	ring_mat.emission_energy_multiplier = 2.5
	var torus := TorusMesh.new()
	torus.inner_radius = 11.0
	torus.outer_radius = 12.0
	_ring = MeshInstance3D.new()
	_ring.mesh = torus
	_ring.material_override = ring_mat
	add_child(_ring)

	var light := OmniLight3D.new()
	light.light_color = Color(0.4, 0.9, 1.0)
	light.light_energy = 6.0
	light.omni_range = 120.0
	add_child(light)


func _process(dt: float) -> void:
	_core.rotate_object_local(Vector3.UP, 0.8 * dt)
	_ring.rotate_object_local(Vector3.RIGHT, 1.3 * dt)
	var pulse := 1.0 + 0.12 * sin(Time.get_ticks_msec() * 0.004)
	_core.scale = Vector3.ONE * pulse
	if not _done and ship != null \
			and ship.global_position.distance_to(global_position) < CAPTURE_RANGE:
		_done = true
		GameState.on_beacon_reached()
