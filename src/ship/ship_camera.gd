class_name ShipCamera
extends Camera3D
## Third-person chase camera: rotation-smoothed follow with speed-scaled FOV
## and a small impact shake. Lives directly under the Universe node so the
## floating-origin rebase moves it together with the ship.

const COCKPIT_EYE := Vector3(0, 0.66, -0.38)

var target: Ship
var cockpit := false              # first-person (rigid) vs chase
var shake := 0.0

var _smooth_basis := Basis()
var _look_yaw := 0.0      # CTRL free-look orbit angles
var _look_pitch := 0.0
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	near = 0.12
	# Far enough that other bodies (the moon ~50 km out, and beyond with the
	# space drive) stay rendered. Reversed-Z float depth keeps near precision
	# fine despite the huge range.
	far = 2000000.0
	current = true


func snap() -> void:
	if target == null:
		return
	_smooth_basis = target.global_transform.basis
	_update_pose(true)


## CTRL + mouse: orbit the camera around the ship without steering it.
func add_look(rel: Vector2) -> void:
	_look_yaw = clampf(_look_yaw - rel.x * 0.005, -2.95, 2.95)
	_look_pitch = clampf(_look_pitch - rel.y * 0.005, -1.30, 1.30)


func is_free_looking() -> bool:
	return absf(_look_yaw) > 0.02 or absf(_look_pitch) > 0.02


func _process(dt: float) -> void:
	if target == null:
		return
	if cockpit:
		# Rigid head attach: the cockpit must not lag behind the hull.
		_smooth_basis = target.global_transform.basis
	else:
		_smooth_basis = _smooth_basis.slerp(target.global_transform.basis, 1.0 - exp(-7.0 * dt)).orthonormalized()
	if not Input.is_key_pressed(KEY_CTRL):
		var k := 1.0 - exp(-9.0 * dt)
		_look_yaw = lerpf(_look_yaw, 0.0, k)
		_look_pitch = lerpf(_look_pitch, 0.0, k)
	shake = maxf(shake - 2.4 * dt, 0.0)
	_update_pose(false)
	var speed := target.velocity.length()
	if cockpit:
		fov = 78.0 + 12.0 * clampf(speed / 520.0, 0.0, 1.0)
	else:
		fov = 70.0 + 22.0 * clampf(speed / 520.0, 0.0, 1.0)


func _update_pose(_instant: bool) -> void:
	var anchor := target.global_position
	# Free-look orbits the chase rig around the ship.
	var eb := _smooth_basis
	if absf(_look_yaw) > 0.0001 or absf(_look_pitch) > 0.0001:
		eb = eb.rotated(eb.y, _look_yaw)
		eb = eb.rotated(eb.x, _look_pitch)
	if cockpit:
		global_transform = Transform3D(eb.orthonormalized(),
			anchor + target.global_transform.basis * COCKPIT_EYE)
		return
	var offset := eb * Vector3(0, 2.1, 7.8)
	var pos := anchor + offset
	if shake > 0.0:
		pos += eb * Vector3(
			_rng.randf_range(-1, 1), _rng.randf_range(-1, 1), 0) * shake * 0.25
	var look_point := anchor + (eb * Vector3(0, 0, -1)) * 60.0
	global_transform = Transform3D(
		Basis.looking_at(look_point - pos, eb.y).orthonormalized(), pos)


func kick(amount: float) -> void:
	shake = minf(shake + amount, 1.5)
