class_name DockZone
extends Node3D
## The hub: fly within DOCK_RANGE of the capital ship to dock — that opens the
## contract board + upgrades (GameState.set_docked) and turns in a finished
## contract. A cyan holo-ring marks the spot. Reuses the Beacon pattern.

const DOCK_RANGE := 1100.0

var ship: Ship
var _ring: MeshInstance3D


func _ready() -> void:
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.emission_enabled = true
	mat.emission = Color(0.35, 0.95, 1.0)
	mat.emission_energy_multiplier = 4.0
	mat.albedo_color = Color(0.5, 0.95, 1.0, 0.5)
	var torus := TorusMesh.new()
	torus.inner_radius = 240.0
	torus.outer_radius = 260.0
	_ring = MeshInstance3D.new()
	_ring.mesh = torus
	_ring.material_override = mat
	_ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_ring)

	var light := OmniLight3D.new()
	light.light_color = Color(0.4, 0.9, 1.0)
	light.light_energy = 5.0
	light.omni_range = 600.0
	add_child(light)


func _process(dt: float) -> void:
	_ring.rotate_object_local(Vector3.UP, 0.4 * dt)
	if ship != null:
		GameState.set_docked(ship.global_position.distance_to(global_position) < DOCK_RANGE)
