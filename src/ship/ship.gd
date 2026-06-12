class_name Ship
extends Node3D
## Player spaceship with a single unified flight model that spans surface
## flight to orbital combat. There is no "mode switch": every atmospheric
## effect (quadratic drag, arcade velocity-alignment lift, control authority
## damping) is scaled by local air density exp(-h/H), which goes to zero on
## ascent — so the handover to pure Newtonian spaceflight is continuous.
##
## Integration is custom (semi-implicit Euler on a Node3D, analytic terrain
## collision against the generator height field) rather than RigidBody3D:
## at planetary scales we want exact control over gravity, rebasing and
## ground response, and no physics-engine surprises during origin shifts.

signal damaged(amount: float)
signal died()
signal respawned()
signal fired()

const MAX_THRUST := 38.0          # m/s^2
const BOOST_MULT := 2.3
const DRAG_K := 0.00115           # quadratic drag coef at sea-level density
const ALIGN_RATE := 3.2           # how strongly velocity follows the nose in air
const SHIP_RADIUS := 2.4
const BOLT_SPEED := 900.0
const FIRE_COOLDOWN := 0.13

const MOUSE_SENS := 0.0026
const PITCH_RATE_MAX := 2.2
const YAW_RATE_MAX := 1.2
const ROLL_RATE := 2.4

var invert_pitch := false         # default: mouse up = nose up ([Y] toggles)

var planet: Planet
var pool: ProjectilePool
var camera: ShipCamera = null
var spawn_transform := Transform3D()

var velocity := Vector3.ZERO
var throttle := 0.35
var boosting := false
var braking := false
var assist := true
var frozen := false               # dev-probe: hold perfectly still
var controls_enabled := true      # false while the pilot is on foot
var invulnerable := false
var auto_fire := false            # dev-probe: hold the trigger down
var autopilot := false            # dev-probe: scripted gravity-turn ascent
var autopilot_t := 0.0

var hull := 100.0
var shield := 100.0
var alive := true
var landed := false
var on_water := false

var _ang_vel := Vector3.ZERO      # pitch, yaw, roll rates (rad/s, local axes)
var _mouse_accum := Vector2.ZERO
var _mouse_rate := Vector2.ZERO
var _fire_cd := 0.0
var _shield_delay := 0.0
var _respawn_timer := 0.0
var _muzzle_side := 1.0

var _trail: GPUParticles3D
var _visual: Node3D


func _ready() -> void:
	_build_visual()


func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		# Hold CTRL to look around freely without steering the ship.
		if Input.is_key_pressed(KEY_CTRL) and camera != null:
			camera.add_look(event.relative)
		else:
			_mouse_accum += event.relative


func _physics_process(dt: float) -> void:
	if frozen:
		_mouse_accum = Vector2.ZERO
		if auto_fire:
			_update_weapons(dt)
		return
	if not alive:
		_respawn_timer -= dt
		if _respawn_timer <= 0.0 or Input.is_key_pressed(KEY_R):
			_respawn()
		return

	if autopilot:
		_run_autopilot(dt)
	elif controls_enabled:
		_read_inputs(dt)
	else:
		throttle = 0.0
		boosting = false
		braking = false
		_mouse_accum = Vector2.ZERO
		_mouse_rate = Vector2.ZERO
	_update_rotation(dt)
	_integrate(dt)
	_collide_ground(dt)
	if controls_enabled:
		_update_weapons(dt)
	_regen_shield(dt)
	if _trail != null:
		_trail.amount_ratio = clampf(throttle + (0.4 if boosting else 0.0), 0.05, 1.0)


# ------------------------------------------------------------------- input

func _read_inputs(dt: float) -> void:
	if Input.is_key_pressed(KEY_W):
		throttle = minf(throttle + 0.7 * dt, 1.0)
	if Input.is_key_pressed(KEY_S):
		throttle = maxf(throttle - 0.7 * dt, 0.0)
	if Input.is_key_pressed(KEY_X):
		throttle = 0.0
	boosting = Input.is_key_pressed(KEY_SHIFT)
	braking = Input.is_key_pressed(KEY_SPACE)


func _update_rotation(dt: float) -> void:
	# Smoothed mouse velocity -> target pitch/yaw rates.
	var inst := _mouse_accum / maxf(dt, 1e-4)
	_mouse_accum = Vector2.ZERO
	_mouse_rate = _mouse_rate.lerp(inst, 1.0 - exp(-25.0 * dt))

	var target := Vector3.ZERO
	if not autopilot:
		var pitch_in := _mouse_rate.y if invert_pitch else -_mouse_rate.y
		target.x = clampf(pitch_in * MOUSE_SENS, -PITCH_RATE_MAX, PITCH_RATE_MAX)
		target.y = clampf(-_mouse_rate.x * MOUSE_SENS * 0.6, -YAW_RATE_MAX, YAW_RATE_MAX)
		if Input.is_key_pressed(KEY_A):
			target.y += YAW_RATE_MAX * 0.8
		if Input.is_key_pressed(KEY_D):
			target.y -= YAW_RATE_MAX * 0.8
		if Input.is_key_pressed(KEY_Q):
			target.z += ROLL_RATE
		if Input.is_key_pressed(KEY_E):
			target.z -= ROLL_RATE

	if assist:
		_ang_vel = _ang_vel.lerp(target, 1.0 - exp(-14.0 * dt))
	else:
		# Drift mode: inputs are torque, rotation has momentum; only air slows it.
		var air := planet.air_density_at(global_position) if planet else 0.0
		_ang_vel += target * 3.0 * dt
		_ang_vel *= 1.0 - clampf((0.05 + 2.0 * air) * dt, 0.0, 0.5)

	var b := global_transform.basis
	b = b.rotated(b.x, _ang_vel.x * dt)
	b = b.rotated(b.y, _ang_vel.y * dt)
	b = b.rotated(-b.z, _ang_vel.z * dt)
	global_transform.basis = b.orthonormalized()


# ----------------------------------------------------------------- physics

func _integrate(dt: float) -> void:
	var fwd := -global_transform.basis.z
	var g := planet.gravity_at(global_position)
	var air := planet.air_density_at(global_position)

	var accel := g
	var thrust := MAX_THRUST * throttle * (BOOST_MULT if boosting else 1.0)
	accel += fwd * thrust

	if braking:
		var up := (global_position - planet.global_position).normalized()
		var agl := planet.altitude_above_terrain(global_position)
		if landed or (agl < 12.0 and velocity.length() < 12.0):
			# VTOL: near the ground SPACE is a vertical thruster — rise off
			# the pad while the hull auto-levels against local gravity.
			accel += up * MAX_THRUST * 1.5
			landed = false
			var fwd2 := -global_transform.basis.z
			var fwd_t := (fwd2 - up * fwd2.dot(up))
			if fwd_t.length_squared() > 1e-4:
				var target := Basis.looking_at(fwd_t.normalized(), up).orthonormalized()
				var q := global_transform.basis.get_rotation_quaternion() \
					.slerp(target.get_rotation_quaternion(), 1.0 - exp(-3.0 * dt))
				global_transform.basis = Basis(q)
		else:
			var vlen := velocity.length()
			if vlen > 0.5:
				accel += -velocity / vlen * minf(MAX_THRUST * 0.9, vlen / dt)

	# Quadratic drag, proportional to air density: vanishes in space.
	accel += -velocity * velocity.length() * DRAG_K * air

	# Flight assist in vacuum: thrusters trim lateral velocity so the ship
	# goes where the nose points (T = drift mode for pure Newtonian flight).
	# Without this, thin air means "I turn but keep flying the old way",
	# which reads as broken controls rather than physics.
	if assist and air < 0.05 and not landed:
		var lat := velocity - fwd * velocity.dot(fwd)
		var ll := lat.length()
		if ll > 0.5:
			accel += -lat / ll * minf(MAX_THRUST * 0.45, ll / dt)

	velocity += accel * dt

	# Arcade lift: in air the velocity vector chases the nose, giving
	# plane-like banking turns. Strength ~ air density, so it fades to pure
	# ballistic flight with altitude.
	var vlen2 := velocity.length()
	if air > 0.002 and vlen2 > 10.0 and not landed:
		var k := clampf(air * ALIGN_RATE * dt * clampf(vlen2 / 60.0, 0.0, 1.0), 0.0, 0.4)
		var vdir := velocity / vlen2
		var ndir := vdir.slerp(fwd, k)
		velocity = ndir * vlen2 * (1.0 - k * 0.05)

	global_position += velocity * dt


func _collide_ground(_dt: float) -> void:
	var lp := global_position - planet.global_position
	var dist := lp.length()
	var dir := lp / dist
	var ground_h := planet.gen.height_at(dir)
	on_water = ground_h < 0.0
	var surf_r := planet.cfg.radius + maxf(ground_h, 0.0) + SHIP_RADIUS
	landed = false
	if dist >= surf_r:
		return

	var n := dir if on_water else planet.gen.surface_normal(dir)
	global_position = planet.global_position + dir * surf_r
	var vn := velocity.dot(n)
	if vn < 0.0:
		var impact := -vn
		var threshold := 10.0 if on_water else 14.0
		if impact > threshold:
			take_damage((impact - threshold) * 3.5, true)
		velocity -= n * vn
	velocity *= 0.86 if on_water else 0.94
	landed = velocity.length() < 3.0 and throttle < 0.05


# ----------------------------------------------------------------- weapons

func _update_weapons(dt: float) -> void:
	_fire_cd -= dt
	if autopilot or pool == null:
		return
	var trigger := auto_fire or (Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
		and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED)
	if trigger and _fire_cd <= 0.0:
		_fire_cd = FIRE_COOLDOWN
		_muzzle_side = -_muzzle_side
		var b := global_transform.basis
		var muzzle := global_position + b * Vector3(2.6 * _muzzle_side, -0.1, -1.2)
		var aim := -b.z
		pool.fire(muzzle, velocity + aim * BOLT_SPEED, ProjectilePool.TEAM_PLAYER, 10.0)
		fired.emit()


# ------------------------------------------------------------------ damage

func take_damage(amount: float, internal_only: bool = false) -> void:
	if not alive or invulnerable:
		return
	if shield > 0.0:
		var absorbed := minf(shield, amount * 0.8)
		shield -= absorbed
		amount -= absorbed
	hull -= amount
	_shield_delay = 4.0
	damaged.emit(amount)
	if hull <= 0.0:
		_die()


func _regen_shield(dt: float) -> void:
	_shield_delay -= dt
	if _shield_delay <= 0.0 and shield < 100.0:
		shield = minf(shield + 9.0 * dt, 100.0)


func _die() -> void:
	alive = false
	hull = 0.0
	_respawn_timer = 3.0
	_visual.visible = false
	Explosion.spawn(get_parent(), global_position, 2.0)
	GameState.on_player_died()
	died.emit()


func _respawn() -> void:
	alive = true
	hull = 100.0
	shield = 100.0
	velocity = Vector3.ZERO
	throttle = 0.35
	_ang_vel = Vector3.ZERO
	global_transform = spawn_transform
	_visual.visible = true
	GameState.on_player_respawned()
	respawned.emit()


# --------------------------------------------------------------- autopilot

## Scripted gravity-turn ascent used by the dev probe to verify the full
## surface-to-orbit transition without a human at the stick. Burns up, tips
## over with altitude, and throttles down once orbital velocity is reached.
func _run_autopilot(dt: float) -> void:
	autopilot_t += dt
	var up := (global_position - planet.global_position).normalized()
	var east := up.cross(Vector3.UP)
	if east.length_squared() < 1e-4:
		east = up.cross(Vector3.RIGHT)
	east = east.normalized()
	var r := (global_position - planet.global_position).length()
	var v_orbit := sqrt(planet.cfg.gm / r)
	var h_speed := (velocity - up * velocity.dot(up)).length()
	var asl := r - planet.cfg.radius
	var in_space := asl > planet.cfg.atmo_height

	if in_space and h_speed >= v_orbit:
		throttle = 0.0
		boosting = false
	else:
		throttle = 1.0
		boosting = autopilot_t > 4.0

	var turn := clampf((asl - 300.0) / 2200.0, 0.0, 0.88)
	var want := (up.lerp(east, turn)).normalized()
	var cur := -global_transform.basis.z
	var ndir := cur.slerp(want, 1.0 - exp(-1.2 * dt))
	var up_ref := up if absf(ndir.dot(up)) < 0.995 else east
	global_transform.basis = Basis.looking_at(ndir, up_ref).orthonormalized()

	if Engine.get_physics_frames() % 240 == 0:
		print("[ascent] t=%4.0fs  asl=%5.0fm  spd=%4.0f (orb %3.0f)  air=%4.2f  %s" % [
			autopilot_t, asl, velocity.length(), v_orbit,
			planet.air_density_at(global_position),
			"ORBIT" if in_space and h_speed >= v_orbit * 0.98 else "ascent"])


# ------------------------------------------------------------------ visual

func _build_visual() -> void:
	_visual = Node3D.new()
	_visual.name = "Visual"
	add_child(_visual)

	var hull_mat := StandardMaterial3D.new()
	hull_mat.albedo_color = Color(0.56, 0.60, 0.66)
	hull_mat.metallic = 0.65
	hull_mat.roughness = 0.42
	var dark_mat := StandardMaterial3D.new()
	dark_mat.albedo_color = Color(0.16, 0.17, 0.20)
	dark_mat.metallic = 0.4
	dark_mat.roughness = 0.6
	var glass_mat := StandardMaterial3D.new()
	glass_mat.albedo_color = Color(0.05, 0.09, 0.12)
	glass_mat.metallic = 0.9
	glass_mat.roughness = 0.12
	var glow_mat := StandardMaterial3D.new()
	glow_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	glow_mat.albedo_color = Color(0.3, 0.85, 1.0)
	glow_mat.emission_enabled = true
	glow_mat.emission = Color(0.3, 0.85, 1.0)
	glow_mat.emission_energy_multiplier = 5.0

	# Fuselage
	_add_part(BoxMesh.new(), hull_mat, Vector3(0, 0, 0.9), Vector3.ZERO, Vector3(1.7, 0.78, 3.2))
	# Nose
	var nose := PrismMesh.new()
	nose.size = Vector3(1.5, 2.6, 0.72)
	_add_part(nose, hull_mat, Vector3(0, 0.0, -2.0), Vector3(-PI / 2.0, 0, 0), Vector3.ONE)
	# Canopy
	_add_part(SphereMesh.new(), glass_mat, Vector3(0, 0.42, -0.6), Vector3.ZERO, Vector3(0.55, 0.30, 0.95))
	# Wings (swept)
	_add_part(BoxMesh.new(), hull_mat, Vector3(2.6, -0.08, 1.0), Vector3(0, -0.30, -0.06), Vector3(3.6, 0.10, 1.5))
	_add_part(BoxMesh.new(), hull_mat, Vector3(-2.6, -0.08, 1.0), Vector3(0, 0.30, 0.06), Vector3(3.6, 0.10, 1.5))
	# Tail fin
	_add_part(BoxMesh.new(), hull_mat, Vector3(0, 0.7, 2.1), Vector3(0.18, 0, 0), Vector3(0.10, 1.15, 1.15))
	# Engine nacelles + glow
	for side in [-1.0, 1.0]:
		var cyl := CylinderMesh.new()
		cyl.top_radius = 0.34
		cyl.bottom_radius = 0.40
		cyl.height = 1.5
		_add_part(cyl, dark_mat, Vector3(0.95 * side, -0.05, 2.0), Vector3(-PI / 2.0, 0, 0), Vector3.ONE)
		_add_part(SphereMesh.new(), glow_mat, Vector3(0.95 * side, -0.05, 2.75), Vector3.ZERO, Vector3(0.30, 0.30, 0.18))
	# Wingtip guns
	for side in [-1.0, 1.0]:
		var gun := CylinderMesh.new()
		gun.top_radius = 0.07
		gun.bottom_radius = 0.09
		gun.height = 1.3
		_add_part(gun, dark_mat, Vector3(2.6 * side, -0.1, -0.9), Vector3(-PI / 2.0, 0, 0), Vector3.ONE)

	# Engine trail
	if DevProbe.is_disabled("trail"):
		return
	_trail = GPUParticles3D.new()
	var pm := ParticleProcessMaterial.new()
	pm.direction = Vector3(0, 0, 1)
	pm.spread = 4.0
	pm.initial_velocity_min = 24.0
	pm.initial_velocity_max = 34.0
	pm.gravity = Vector3.ZERO
	pm.scale_min = 0.10
	pm.scale_max = 0.22
	pm.color_ramp = _trail_gradient()
	_trail.process_material = pm
	_trail.amount = 180
	_trail.lifetime = 0.45
	_trail.local_coords = true
	_trail.position = Vector3(0, -0.05, 2.6)
	var quad := QuadMesh.new()
	quad.size = Vector2(0.5, 0.5)
	var tmat := StandardMaterial3D.new()
	tmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	tmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	tmat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	tmat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	tmat.vertex_color_use_as_albedo = true
	tmat.albedo_color = Color(0.5, 0.9, 1.0)
	tmat.emission_enabled = true
	tmat.emission = Color(0.3, 0.8, 1.0)
	tmat.emission_energy_multiplier = 2.5
	quad.material = tmat
	_trail.draw_pass_1 = quad
	_visual.add_child(_trail)


func _trail_gradient() -> GradientTexture1D:
	var grad := Gradient.new()
	grad.set_color(0, Color(0.75, 0.95, 1.0, 0.9))
	grad.set_color(1, Color(0.1, 0.3, 0.8, 0.0))
	var gt := GradientTexture1D.new()
	gt.gradient = grad
	return gt


func _add_part(mesh: Mesh, mat: Material, pos: Vector3, rot: Vector3, scl: Vector3) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = pos
	mi.rotation = rot
	mi.scale = scl
	_visual.add_child(mi)
