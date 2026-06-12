class_name Pilot
extends Node3D
## First-person on-foot controller for the planet surface. Same philosophy
## as the ship: custom integration against the analytic height field, so
## walking works identically anywhere on the sphere — gravity is radial,
## "up" is your local vertical, and the horizon curves away correctly.
##
## WASD move (relative to view), SHIFT run, SPACE jump, mouse look.
## Main handles F (board ship) and mode switching.

const EYE := 1.65
const WALK_SPEED := 6.0
const RUN_SPEED := 12.5
const JUMP_V := 5.5
const GROUND_ACCEL := 28.0
const AIR_ACCEL := 4.0

var planet: Planet
var velocity := Vector3.ZERO
var on_ground := false
var frozen := false

var camera: Camera3D
var _heading := Vector3.FORWARD     # tangent-plane facing direction
var _pitch := 0.0


func _ready() -> void:
	camera = Camera3D.new()
	camera.near = 0.05
	camera.far = 90000.0
	camera.position = Vector3.ZERO   # node origin IS the eye
	add_child(camera)


func activate(world_pos: Vector3, face_dir: Vector3) -> void:
	global_position = world_pos
	_heading = face_dir
	velocity = Vector3.ZERO
	camera.current = true


func _input(event: InputEvent) -> void:
	if frozen or not camera.current:
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		var up := _up()
		_heading = _heading.rotated(up, -event.relative.x * 0.0024).normalized()
		_pitch = clampf(_pitch - event.relative.y * 0.0024, -1.45, 1.45)


func _up() -> Vector3:
	return (global_position - planet.global_position).normalized()


func _physics_process(dt: float) -> void:
	if frozen:
		return
	var up := _up()
	# Re-orthogonalize the heading against the local vertical (it drifts as
	# you walk around the sphere).
	_heading = (_heading - up * _heading.dot(up)).normalized()
	var right := _heading.cross(up).normalized()

	# Eye orientation: yaw frame + head pitch.
	global_transform.basis = Basis(right, up, -_heading).orthonormalized()
	camera.rotation = Vector3(_pitch, 0, 0)

	# Movement wish in the tangent plane.
	var wish := Vector3.ZERO
	if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		if Input.is_key_pressed(KEY_W):
			wish += _heading
		if Input.is_key_pressed(KEY_S):
			wish -= _heading
		if Input.is_key_pressed(KEY_D):
			wish += right
		if Input.is_key_pressed(KEY_A):
			wish -= right
	if wish.length_squared() > 0.01:
		wish = wish.normalized() * (RUN_SPEED if Input.is_key_pressed(KEY_SHIFT) else WALK_SPEED)

	var v_radial := up * velocity.dot(up)
	var v_tan := velocity - v_radial
	var accel := GROUND_ACCEL if on_ground else AIR_ACCEL
	v_tan = v_tan.move_toward(wish, accel * dt)
	velocity = v_tan + v_radial

	velocity += planet.gravity_at(global_position) * dt
	if on_ground and Input.is_key_pressed(KEY_SPACE):
		velocity += up * JUMP_V
		on_ground = false

	global_position += velocity * dt

	# Analytic ground: stand on terrain, or on the seabed in shallows
	# (knee-deep wading; deep water just stops being walkable terrain).
	var lp := global_position - planet.global_position
	var dist := lp.length()
	var dir := lp / dist
	var ground_h := maxf(planet.gen.height_at(dir), -1.2)
	var stand_r := planet.cfg.radius + ground_h + EYE
	if dist <= stand_r + 0.02:
		global_position = planet.global_position + dir * stand_r
		var vn := velocity.dot(dir)
		if vn < 0.0:
			velocity -= dir * vn
		on_ground = true
	else:
		on_ground = dist <= stand_r + 0.25
