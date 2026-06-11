class_name Drone
extends Node3D
## Target drone: orbits a surface anchor point on a scripted circle (cheap,
## deterministic, no physics), takes hits from the projectile pool and fires
## simple lead-predicted bolts back at the player.

signal destroyed(drone: Drone)

const ENEMY_BOLT_SPEED := 360.0

var planet: Planet
var ship: Ship
var pool: ProjectilePool

var anchor_dir := Vector3.UP      # planet-local unit vector to orbit centre
var altitude := 400.0
var orbit_radius := 90.0
var speed := 32.0
var phase := 0.0
var hp := 30.0
var alive := true

var _t1 := Vector3.ZERO
var _t2 := Vector3.ZERO
var _fire_cd := 0.0
var _flash := 0.0
var _body_mat: StandardMaterial3D
var _ring: MeshInstance3D
var _rng := RandomNumberGenerator.new()


func setup(p_planet: Planet, p_ship: Ship, p_pool: ProjectilePool,
		p_anchor: Vector3, p_alt: float, p_seed: int) -> void:
	planet = p_planet
	ship = p_ship
	pool = p_pool
	anchor_dir = p_anchor.normalized()
	altitude = p_alt
	_rng.seed = p_seed
	orbit_radius = _rng.randf_range(60.0, 160.0)
	speed = _rng.randf_range(24.0, 46.0)
	phase = _rng.randf_range(0.0, TAU)
	_fire_cd = _rng.randf_range(1.0, 3.0)
	_t1 = anchor_dir.cross(Vector3.UP)
	if _t1.length_squared() < 1e-4:
		_t1 = anchor_dir.cross(Vector3.RIGHT)
	_t1 = _t1.normalized()
	_t2 = anchor_dir.cross(_t1).normalized()


func _ready() -> void:
	_build_visual()


func _physics_process(dt: float) -> void:
	if not alive:
		return
	var center := anchor_dir * (planet.cfg.radius + altitude)
	var lp := center
	if orbit_radius >= 1.0 and speed > 0.0:
		phase += speed / orbit_radius * dt
		lp += (_t1 * cos(phase) + _t2 * sin(phase)) * orbit_radius
	lp += anchor_dir * sin(Time.get_ticks_msec() * 0.001 + phase * 3.0) * 5.0
	var prev := global_position
	global_position = planet.global_position + lp
	var vel := global_position - prev
	if vel.length_squared() > 1e-3 and absf(vel.normalized().dot(anchor_dir)) < 0.98:
		look_at(global_position + vel, anchor_dir)

	if _ring != null:
		_ring.rotate_object_local(Vector3.UP, 2.2 * dt)
	if _flash > 0.0:
		_flash -= 4.0 * dt
		_body_mat.emission_energy_multiplier = maxf(_flash, 0.0) * 8.0

	_update_fire(dt)


func _update_fire(dt: float) -> void:
	_fire_cd -= dt
	if _fire_cd > 0.0 or ship == null or not ship.alive or ship.frozen or pool == null:
		return
	var to_ship := ship.global_position - global_position
	var dist := to_ship.length()
	if dist > 950.0:
		return
	_fire_cd = _rng.randf_range(1.8, 3.0)
	# Two-pass lead prediction, with deliberate spread so it's dodgeable.
	var t_est := dist / ENEMY_BOLT_SPEED
	var aim_point := ship.global_position + ship.velocity * t_est
	t_est = (aim_point - global_position).length() / ENEMY_BOLT_SPEED
	aim_point = ship.global_position + ship.velocity * t_est
	var aim := (aim_point - global_position).normalized()
	var spread := 0.018
	aim = (aim + Vector3(_rng.randf_range(-spread, spread),
		_rng.randf_range(-spread, spread),
		_rng.randf_range(-spread, spread))).normalized()
	pool.fire(global_position + aim * 4.0, aim * ENEMY_BOLT_SPEED, ProjectilePool.TEAM_ENEMY, 7.0)


func take_damage(amount: float) -> void:
	if not alive:
		return
	hp -= amount
	_flash = 1.0
	if hp <= 0.0:
		alive = false
		Explosion.spawn(get_parent(), global_position, 1.2)
		GameState.on_drone_killed()
		destroyed.emit(self)
		queue_free()


func _build_visual() -> void:
	_body_mat = StandardMaterial3D.new()
	_body_mat.albedo_color = Color(0.22, 0.20, 0.24)
	_body_mat.metallic = 0.8
	_body_mat.roughness = 0.35
	_body_mat.emission_enabled = true
	_body_mat.emission = Color(1.0, 0.25, 0.2)
	_body_mat.emission_energy_multiplier = 0.0

	var body := SphereMesh.new()        # 4 segments x 2 rings = octahedron
	body.radius = 1.7
	body.height = 3.4
	body.radial_segments = 4
	body.rings = 2
	var bmi := MeshInstance3D.new()
	bmi.mesh = body
	bmi.material_override = _body_mat
	add_child(bmi)

	var core_mat := StandardMaterial3D.new()
	core_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	core_mat.emission_enabled = true
	core_mat.emission = Color(1.0, 0.30, 0.18)
	core_mat.emission_energy_multiplier = 4.0
	core_mat.albedo_color = Color(1.0, 0.4, 0.3)
	var core := SphereMesh.new()
	core.radius = 0.55
	core.height = 1.1
	var cmi := MeshInstance3D.new()
	cmi.mesh = core
	cmi.material_override = core_mat
	add_child(cmi)

	var ring_mat := StandardMaterial3D.new()
	ring_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	ring_mat.emission_enabled = true
	ring_mat.emission = Color(1.0, 0.45, 0.25)
	ring_mat.emission_energy_multiplier = 2.2
	ring_mat.albedo_color = Color(1.0, 0.5, 0.3)
	var torus := TorusMesh.new()
	torus.inner_radius = 2.1
	torus.outer_radius = 2.35
	_ring = MeshInstance3D.new()
	_ring.mesh = torus
	_ring.material_override = ring_mat
	add_child(_ring)
