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
const DRIVE_EXIT_SPEED := 60.0    # speed the drive brakes back to on release
const DRIVE_CRUISE_MAX := 12000.0 # deep-space hyperdrive top speed (m/s)
const DRIVE_BRAKE := 2700.0       # release-brake decel (m/s^2): sheds cruise-max
                                  # in ~4.5 s regardless of how fast you were going
const DRIVE_EXIT_TIME := DRIVE_CRUISE_MAX / DRIVE_BRAKE + 1.5  # armed long enough
                                  # to finish the bleed from full speed (~6 s)
const ALIGN_RATE := 3.2           # how strongly velocity follows the nose in air
# Arcade flight assist (vacuum): throttle commands a cruise speed along the nose,
# momentum snaps to follow it. Gives the advanced ship inertia-damped, point-and-go
# handling in space. Toggle off (T) for raw Newtonian drift.
const ARCADE_SPEED := 460.0       # full-throttle cruise (m/s); boost multiplies it
const ARCADE_ACCEL := 95.0        # how fast speed eases to the commanded cruise (m/s^2)
const ARCADE_TURN := 4.5          # how fast momentum re-points to the nose (per s)
const SHIP_RADIUS := 2.4
const BOLT_SPEED := 900.0
const FIRE_COOLDOWN := 0.13

const MOUSE_SENS := 0.0026
const PITCH_RATE_MAX := 2.2
const YAW_RATE_MAX := 1.2
const ROLL_RATE := 2.4

var invert_pitch := false         # default: mouse up = nose up ([Y] toggles)

var planet: Planet                # the body you are currently nearest
var bodies: Array = []            # all gravitating bodies (planet, moon, ...)
var pool: ProjectilePool
var camera: ShipCamera = null
var spawn_transform := Transform3D()
var drive_active := false         # space-drive cruise engaged this frame
var _drive_exit_t := 0.0          # release-brake countdown after using the drive
## Artistic relativistic-effect strength (0..~0.85), an apparent β driven by
## drive speed. Real β at 3500 m/s is ~1e-5 (invisible), so the SR visuals
## (aberration/Doppler/beaming in the starfield + post) are scaled by this.
var warp_beta := 0.0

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

# Upgrade-driven stats (bought at the dock; set via apply_upgrades).
var bolt_damage := 10.0
var shield_max := 100.0
var drive_mult := 1.0             # hyperdrive top-speed multiplier
var scan_mult := 1.0              # survey scan-speed multiplier


## Apply the GameState upgrade levels to the ship stats.
func apply_upgrades(up: Dictionary) -> void:
	bolt_damage = 10.0 + 5.0 * float(up.get("weapon", 0))
	shield_max = 100.0 + 40.0 * float(up.get("shield", 0))
	drive_mult = 1.0 + 0.35 * float(up.get("drive", 0))
	scan_mult = 1.0 + 0.5 * float(up.get("scan", 0))

var _ang_vel := Vector3.ZERO      # pitch, yaw, roll rates (rad/s, local axes)
var _mouse_accum := Vector2.ZERO
var _mouse_rate := Vector2.ZERO
var _fire_cd := 0.0
var _shield_delay := 0.0
var _respawn_timer := 0.0
var _muzzle_side := 1.0

var _trail: GPUParticles3D
var _visual: Node3D
var _cockpit: Node3D
var _stick: Node3D
var _holo: MeshInstance3D
var _holo_mat: ShaderMaterial
var _canopy: MeshInstance3D
var _fuselage: MeshInstance3D
var _nose: MeshInstance3D
var cockpit_mode := false
var hologram_on := true
var beacon_ref: Node3D = null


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

	# Whichever body you are nearest is "the planet" for atmosphere,
	# collision and altitude; gravity sums over all of them in _integrate.
	if bodies.size() > 1:
		planet = _nearest_body()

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
	_collide_ring()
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
		# Aerodynamic weathervane: at airspeed in atmosphere the airflow
		# torques the nose toward the velocity vector — you cannot pirouette
		# 180 deg and keep flying backwards; turn by flying the turn. Fades
		# with air density: in vacuum free rotation (and retro thrust) is
		# correct and required for orbital flight.
		var air_w := planet.air_density_at(global_position) if planet != null else 0.0
		var vlen_w := velocity.length()
		if air_w > 0.002 and vlen_w > 12.0 and not landed:
			var fwd_w := -global_transform.basis.z
			var axis := fwd_w.cross(velocity / vlen_w)  # |axis| = sin(AoA)
			var kw := 1.9 * air_w * clampf(vlen_w / 50.0, 0.0, 1.5)
			target.x = clampf(target.x + axis.dot(global_transform.basis.x) * kw, -3.5, 3.5)
			target.y = clampf(target.y + axis.dot(global_transform.basis.y) * kw, -3.5, 3.5)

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

## The body whose surface is closest (used for atmosphere/collision/altitude).
func _nearest_body() -> Planet:
	var best: Planet = bodies[0]
	var best_d := INF
	for b in bodies:
		var p := b as Planet
		var d := (global_position - p.global_position).length() - p.cfg.radius
		if d < best_d:
			best_d = d
			best = p
	return best


func _integrate(dt: float) -> void:
	var fwd := -global_transform.basis.z
	# Gravity is the sum of every body's pull (you feel the moon near it).
	var g := Vector3.ZERO
	if bodies.is_empty():
		g = planet.gravity_at(global_position)
	else:
		for b in bodies:
			g += (b as Planet).gravity_at(global_position)
	var air := planet.air_density_at(global_position)

	var accel := g
	var thrust := MAX_THRUST * throttle * (BOOST_MULT if boosting else 1.0)
	accel += fwd * thrust

	# Space drive (hold G in vacuum): rapid interplanetary cruise along the
	# nose. Target speed scales with altitude over the nearest body, so you
	# auto-decelerate on approach and never tunnel through terrain.
	drive_active = false
	if controls_enabled and not autopilot and Input.is_key_pressed(KEY_G) \
			and air < 0.02 and not landed:
		var alt := planet.altitude_above_terrain(global_position)
		var cmax := DRIVE_CRUISE_MAX * drive_mult        # hyperdrive upgrade
		var cruise := clampf(alt * 0.9, 140.0, cmax)
		var along := velocity.dot(fwd)
		if along < cruise:
			accel += fwd * MAX_THRUST * 40.0
		else:
			accel += -fwd * MAX_THRUST * 22.0   # bleed back to the cap
		# Hard-trim lateral drift so the drive flies dead straight.
		var lat0 := velocity - fwd * along
		var ll0 := lat0.length()
		if ll0 > 0.5:
			accel += -lat0 / ll0 * minf(MAX_THRUST * 4.0, ll0 / dt)
		drive_active = true
		_drive_exit_t = cmax / DRIVE_BRAKE + 1.5         # brake covers the upgraded top speed
	elif _drive_exit_t > 0.0 and not autopilot and air < 0.02 and not landed:
		# Dropping out of the drive: brake the cruise velocity back down instead
		# of coasting at warp speed forever (vacuum has no drag to do it). Armed
		# only just after the drive was used, so it never touches the ascent
		# autopilot or ordinary Newtonian coasting below DRIVE_EXIT_SPEED.
		_drive_exit_t -= dt
		var sp := velocity.length()
		if sp > DRIVE_EXIT_SPEED:
			accel += -velocity / sp * minf(DRIVE_BRAKE, (sp - DRIVE_EXIT_SPEED) / dt)
		else:
			_drive_exit_t = 0.0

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
	# Heavily amplified off-axis — sideslip or backwards flight presents
	# the airframe broadside to the airstream (up to ~4.6x drag reversed).
	var vlen0 := velocity.length()
	var aoa_mult := 1.0
	if vlen0 > 1.0:
		aoa_mult = 1.0 + 1.8 * (1.0 - clampf((velocity / vlen0).dot(fwd), -1.0, 1.0))
	accel += -velocity * vlen0 * DRAG_K * air * aoa_mult

	# Autopilot keeps the old lateral trim so the scripted gravity-turn ascent
	# stays clean (the player gets the fuller arcade assist below instead).
	if autopilot and air < 0.05 and not landed:
		var alat := velocity - fwd * velocity.dot(fwd)
		var all := alat.length()
		if all > 0.5:
			accel += -alat / all * minf(MAX_THRUST * 0.45, all / dt)

	velocity += accel * dt

	# Arcade flight assist (vacuum). The throttle commands a cruise speed along
	# the nose; velocity eases toward it, so backing off the throttle
	# DECELERATES you (no endless Newtonian drift) and your momentum snaps to
	# follow where you point — inertia-damped, point-and-go handling for the
	# advanced ship. T toggles it off for raw drift. Off during the hyperdrive,
	# its release-brake, the SPACE brake and the ascent autopilot.
	if assist and air < 0.05 and not landed and not drive_active and not autopilot \
			and _drive_exit_t <= 0.0 and not braking:
		var spd := velocity.length()
		if spd > 3.0:                                   # re-point momentum to the nose
			velocity = (velocity / spd).slerp(fwd, clampf(ARCADE_TURN * dt, 0.0, 0.6)) * spd
		var target := throttle * ARCADE_SPEED * (BOOST_MULT if boosting else 1.0)
		spd = velocity.length()
		var nspd := move_toward(spd, target, ARCADE_ACCEL * dt)
		velocity = (velocity / spd if spd > 0.001 else fwd) * nspd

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

	# Apparent β for the relativistic visuals: ramps with cruise speed, but only
	# in drive context (engaged or still bleeding off on release) so ordinary
	# flight/orbit never warps. Smoothed so it spools up/down over ~1 s.
	var beta_target := 0.0
	if drive_active or _drive_exit_t > 0.0:
		beta_target = clampf((velocity.length() - 150.0) / (DRIVE_CRUISE_MAX * drive_mult - 150.0), 0.0, 1.0) * 0.85
	warp_beta = lerpf(warp_beta, beta_target, 1.0 - exp(-3.0 * dt))


func _collide_ground(_dt: float) -> void:
	var lp := global_position - planet.global_position
	var dist := lp.length()
	var dir := lp / dist
	var surf_r: float
	if planet.cfg.is_gas_giant:
		# Only the small solid nucleus collides — you fall straight through gas.
		on_water = false
		surf_r = planet.cfg.nucleus_radius + SHIP_RADIUS
	else:
		var ground_h := planet.gen.height_at(dir)
		on_water = ground_h < 0.0
		surf_r = planet.cfg.radius + maxf(ground_h, 0.0) + SHIP_RADIUS
	landed = false
	if dist >= surf_r:
		return

	var n := dir if (on_water or planet.cfg.is_gas_giant) else planet.gen.surface_normal(dir)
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


## Crash off a large asteroid when flying through a gas giant's ring. Small
## debris is visual-only; only the big rocks (RingField._big) are solid.
func _collide_ring() -> void:
	if not planet.cfg.is_gas_giant or planet.ring_field == null:
		return
	var hit := planet.ring_field.collide(global_position, SHIP_RADIUS)
	if hit.is_empty():
		return
	var c: Vector3 = hit.center
	var n := (global_position - c).normalized()
	global_position = c + n * (float(hit.radius) + SHIP_RADIUS)
	var vn := velocity.dot(n)
	if vn < 0.0:
		var impact := -vn
		if impact > 16.0:
			take_damage((impact - 16.0) * 3.0, true)
		velocity -= n * vn * 1.2          # bounce off
	velocity *= 0.97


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
		pool.fire(muzzle, velocity + aim * BOLT_SPEED, ProjectilePool.TEAM_PLAYER, bolt_damage)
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
	if _shield_delay <= 0.0 and shield < shield_max:
		shield = minf(shield + 9.0 * dt, shield_max)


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
	shield = shield_max
	velocity = Vector3.ZERO
	throttle = 0.35
	_ang_vel = Vector3.ZERO
	_drive_exit_t = 0.0
	warp_beta = 0.0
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
	_fuselage = _add_part(BoxMesh.new(), hull_mat, Vector3(0, 0, 0.9), Vector3.ZERO, Vector3(1.7, 0.78, 3.2))
	# Nose
	var nose := PrismMesh.new()
	nose.size = Vector3(1.5, 2.6, 0.72)
	_nose = _add_part(nose, hull_mat, Vector3(0, 0.0, -2.0), Vector3(-PI / 2.0, 0, 0), Vector3.ONE)
	# Canopy
	_canopy = _add_part(SphereMesh.new(), glass_mat, Vector3(0, 0.42, -0.6), Vector3.ZERO, Vector3(0.55, 0.30, 0.95))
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

	_build_cockpit()


## Interior set, visible only in first person (V): console with emissive
## screens, input-tilting control stick, canopy struts, and the holographic
## planet globe (M) — kept world-aligned so its geography and blips always
## match the real planet below.
func _build_cockpit() -> void:
	_cockpit = Node3D.new()
	_cockpit.name = "Cockpit"
	_cockpit.visible = false
	_visual.add_child(_cockpit)

	var dark := StandardMaterial3D.new()
	dark.albedo_color = Color(0.10, 0.11, 0.13)
	dark.roughness = 0.7
	var dark2 := StandardMaterial3D.new()
	dark2.albedo_color = Color(0.15, 0.16, 0.19)
	dark2.roughness = 0.85

	# Cockpit TUB: interior surfaces everywhere the eye can look down or
	# back, so the exterior shell can be hidden with no see-through holes.
	var floor_p := MeshInstance3D.new()
	floor_p.mesh = BoxMesh.new()
	floor_p.position = Vector3(0, 0.26, -0.42)
	floor_p.scale = Vector3(0.92, 0.05, 1.45)
	floor_p.material_override = dark2
	_cockpit.add_child(floor_p)

	for side in [-1.0, 1.0]:
		var wall := MeshInstance3D.new()
		wall.mesh = BoxMesh.new()
		wall.position = Vector3(0.45 * side, 0.33, -0.42)
		wall.scale = Vector3(0.06, 0.20, 1.45)
		wall.material_override = dark2
		_cockpit.add_child(wall)

	var bulkhead := MeshInstance3D.new()
	bulkhead.mesh = BoxMesh.new()
	bulkhead.position = Vector3(0, 0.46, 0.32)
	bulkhead.scale = Vector3(0.92, 0.46, 0.07)
	bulkhead.material_override = dark2
	_cockpit.add_child(bulkhead)

	# Dash: rises above the hull line so it reads from the seat.
	var console := MeshInstance3D.new()
	console.mesh = BoxMesh.new()
	console.position = Vector3(0, 0.30, -1.22)
	console.rotation.x = -0.30
	console.scale = Vector3(0.86, 0.12, 0.28)
	console.material_override = dark
	_cockpit.add_child(console)

	for s in [[-0.20, Color(0.25, 0.9, 1.0)], [0.18, Color(1.0, 0.62, 0.22)]]:
		var scr := MeshInstance3D.new()
		scr.mesh = BoxMesh.new()
		scr.position = Vector3(s[0], 0.365, -1.17)
		scr.rotation.x = -0.30
		scr.scale = Vector3(0.24, 0.010, 0.105)
		var sm := StandardMaterial3D.new()
		sm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		sm.albedo_color = s[1]
		sm.emission_enabled = true
		sm.emission = s[1]
		sm.emission_energy_multiplier = 1.6
		scr.material_override = sm
		_cockpit.add_child(scr)

	# Control stick on a pivot so it tilts around its base with your input.
	_stick = Node3D.new()
	_stick.position = Vector3(0.27, 0.25, -0.80)
	_cockpit.add_child(_stick)
	var rod := MeshInstance3D.new()
	var rod_m := CylinderMesh.new()
	rod_m.top_radius = 0.011
	rod_m.bottom_radius = 0.016
	rod_m.height = 0.15
	rod.mesh = rod_m
	rod.position = Vector3(0, 0.075, 0)
	rod.material_override = dark
	_stick.add_child(rod)
	var knob := MeshInstance3D.new()
	var knob_m := SphereMesh.new()
	knob_m.radius = 0.022
	knob_m.height = 0.044
	knob.mesh = knob_m
	knob.position = Vector3(0, 0.16, 0)
	knob.material_override = dark
	_stick.add_child(knob)

	# Canopy frame struts.
	for side in [-1.0, 1.0]:
		var strut := MeshInstance3D.new()
		strut.mesh = BoxMesh.new()
		strut.position = Vector3(0.55 * side, 0.62, -0.50)
		strut.rotation = Vector3(0.55, 0, -0.55 * side)
		strut.scale = Vector3(0.022, 0.62, 0.022)
		strut.material_override = dark
		_cockpit.add_child(strut)

	# Hologram pedestal + globe (left side of the dash, like the sketch).
	var ped := MeshInstance3D.new()
	var ped_m := CylinderMesh.new()
	ped_m.top_radius = 0.032
	ped_m.bottom_radius = 0.045
	ped_m.height = 0.04
	ped.mesh = ped_m
	ped.position = Vector3(-0.31, 0.38, -1.16)
	ped.material_override = dark
	_cockpit.add_child(ped)

	_holo_mat = ShaderMaterial.new()
	_holo_mat.shader = preload("res://shaders/hologram.gdshader")
	_holo_mat.set_shader_parameter("map_tex", _build_map_texture())
	var globe := SphereMesh.new()
	globe.radius = 0.062
	globe.height = 0.124
	globe.radial_segments = 48
	globe.rings = 24
	_holo = MeshInstance3D.new()
	_holo.mesh = globe
	_holo.material_override = _holo_mat
	_holo.position = Vector3(-0.31, 0.465, -1.16)
	_holo.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_cockpit.add_child(_holo)


## Bake a small lat-long colour map of the whole planet for the hologram
## (coarse sampling spacing: macro shape only, ~0.3 s once at startup).
func _build_map_texture() -> ImageTexture:
	var w := 192
	var hg := 96
	var img := Image.create(w, hg, false, Image.FORMAT_RGB8)
	for y in range(hg):
		var lat := PI * (float(y) + 0.5) / float(hg)
		var sy := sin(lat)
		var cy := cos(lat)
		for x in range(w):
			var lon := TAU * (float(x) + 0.5) / float(w) - PI
			var dir := Vector3(sy * cos(lon), cy, sy * sin(lon))
			var h := planet.gen.height_at(dir, 60.0)
			var col: Color
			if h < 0.0:
				col = Color(0.05, 0.16, 0.32).lerp(
					Color(0.10, 0.38, 0.50), clampf(1.0 + h / 220.0, 0.0, 1.0))
			elif h < 8.0:
				col = Color(0.72, 0.68, 0.48)
			elif h < 140.0:
				col = Color(0.18, 0.48, 0.24)
			elif h < 280.0:
				col = Color(0.45, 0.38, 0.30)
			else:
				col = Color(0.90, 0.93, 0.95)
			img.set_pixel(x, y, col)
	return ImageTexture.create_from_image(img)


## V: first-person cockpit <-> third-person chase. Inside, the fuselage
## roof/nose/canopy are hidden (otherwise the view-down is their flat grey
## top); the cockpit TUB provides interior surfaces in every downward and
## rearward direction, so there are no see-through holes. Wings, tail and
## nacelles stay visible outside the coaming.
func set_cockpit_mode(on: bool) -> void:
	cockpit_mode = on
	_cockpit.visible = on
	_canopy.visible = not on
	_fuselage.visible = not on
	_nose.visible = not on
	if camera != null:
		camera.cockpit = on


## VR: the flat-screen HUD is rendered to a SubViewport and shown on this
## panel above the dash (CanvasLayers are invisible in XR).
func attach_hud_panel(tex: Texture2D) -> void:
	var quad := MeshInstance3D.new()
	var qm := QuadMesh.new()
	qm.size = Vector2(0.52, 0.26)
	quad.mesh = qm
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_texture = tex
	quad.material_override = m
	quad.position = Vector3(0, 0.47, -1.18)
	quad.rotation.x = -0.18
	_cockpit.add_child(quad)


func toggle_hologram() -> void:
	hologram_on = not hologram_on
	_holo.visible = hologram_on


func _process(_dt: float) -> void:
	if _holo != null and cockpit_mode and hologram_on:
		# World-align the globe (planet never rotates, so world == planet
		# frame): geography and blips stay true while the ship banks.
		_holo.global_transform.basis = Basis.IDENTITY.scaled(Vector3.ONE)
		var pdir := (global_position - planet.global_position).normalized()
		_holo_mat.set_shader_parameter("ship_dir", pdir)
		if beacon_ref != null:
			_holo_mat.set_shader_parameter("beacon_dir",
				(beacon_ref.global_position - planet.global_position).normalized())
	if _stick != null and cockpit_mode:
		_stick.rotation = Vector3(-_ang_vel.x * 0.16, 0.0, -_ang_vel.z * 0.10)


func _trail_gradient() -> GradientTexture1D:
	var grad := Gradient.new()
	grad.set_color(0, Color(0.75, 0.95, 1.0, 0.9))
	grad.set_color(1, Color(0.1, 0.3, 0.8, 0.0))
	var gt := GradientTexture1D.new()
	gt.gradient = grad
	return gt


func _add_part(mesh: Mesh, mat: Material, pos: Vector3, rot: Vector3, scl: Vector3) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = pos
	mi.rotation = rot
	mi.scale = scl
	_visual.add_child(mi)
	return mi
