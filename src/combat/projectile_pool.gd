class_name ProjectilePool
extends Node3D
## All weapon bolts in the game, simulated in one place and rendered as a
## single MultiMesh (one draw call regardless of count). Hit detection is
## segment-vs-sphere against ships/drones plus an analytic terrain test —
## no physics engine involved, so origin rebasing is a trivial offset.

const MAX_BOLTS := 96
const TEAM_PLAYER := 0
const TEAM_ENEMY := 1

var planet: Planet
var ship: Ship
var get_drones: Callable          # -> Array[Drone]

var _count := 0
var _pos: Array[Vector3] = []
var _vel: Array[Vector3] = []
var _life: PackedFloat32Array = PackedFloat32Array()
var _team: PackedInt32Array = PackedInt32Array()
var _dmg: PackedFloat32Array = PackedFloat32Array()
var _mm: MultiMesh
var _mmi: MultiMeshInstance3D


func _ready() -> void:
	_pos.resize(MAX_BOLTS)
	_vel.resize(MAX_BOLTS)
	_life.resize(MAX_BOLTS)
	_team.resize(MAX_BOLTS)
	_dmg.resize(MAX_BOLTS)

	_mm = MultiMesh.new()
	_mm.transform_format = MultiMesh.TRANSFORM_3D
	_mm.use_colors = true
	var capsule := CapsuleMesh.new()
	capsule.radius = 0.14
	capsule.height = 3.2
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.vertex_color_use_as_albedo = true
	mat.emission_enabled = true
	mat.emission = Color(1, 1, 1)
	mat.emission_energy_multiplier = 1.0
	capsule.material = mat
	_mm.mesh = capsule
	_mm.instance_count = MAX_BOLTS
	_mm.visible_instance_count = 0
	_mmi = MultiMeshInstance3D.new()
	_mmi.multimesh = _mm
	_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# Bolts roam the whole play volume; skip frustum-culling surprises.
	_mmi.custom_aabb = AABB(Vector3(-5e4, -5e4, -5e4), Vector3(1e5, 1e5, 1e5))
	add_child(_mmi)


func fire(from: Vector3, vel: Vector3, team: int, damage: float) -> void:
	if _count >= MAX_BOLTS:
		return
	_pos[_count] = from
	_vel[_count] = vel
	_life[_count] = 3.2
	_team[_count] = team
	_dmg[_count] = damage
	_count += 1


func on_origin_shift(delta: Vector3) -> void:
	for i in range(_count):
		_pos[i] += delta


func _physics_process(dt: float) -> void:
	var drones: Array = get_drones.call() if get_drones.is_valid() else []
	var i := 0
	while i < _count:
		var prev: Vector3 = _pos[i]
		var next: Vector3 = prev + _vel[i] * dt
		_life[i] -= dt
		var dead := _life[i] <= 0.0

		if not dead and _team[i] == TEAM_PLAYER:
			for d in drones:
				if d.alive and _seg_hits(prev, next, d.global_position, 3.2):
					d.take_damage(_dmg[i])
					Explosion.spawn(get_parent(), d.global_position, 0.35)
					dead = true
					break
		elif not dead and _team[i] == TEAM_ENEMY and ship != null and ship.alive:
			if _seg_hits(prev, next, ship.global_position, 3.0):
				ship.take_damage(_dmg[i])
				dead = true

		if not dead and planet != null:
			var lp := next - planet.global_position
			var r := lp.length()
			if r < planet.cfg.radius + planet.cfg.max_mountain_height + 80.0:
				if r < planet.collision_radius(lp / r) + 0.3:
					Explosion.spawn(get_parent(), next, 0.30)
					dead = true

		if dead:
			_count -= 1
			_pos[i] = _pos[_count]
			_vel[i] = _vel[_count]
			_life[i] = _life[_count]
			_team[i] = _team[_count]
			_dmg[i] = _dmg[_count]
		else:
			_pos[i] = next
			i += 1

	_write_multimesh()


func _seg_hits(a: Vector3, b: Vector3, c: Vector3, radius: float) -> bool:
	var ab := b - a
	var len2 := ab.length_squared()
	var t := 0.0
	if len2 > 1e-8:
		t = clampf((c - a).dot(ab) / len2, 0.0, 1.0)
	return (a + ab * t).distance_squared_to(c) <= radius * radius


func _write_multimesh() -> void:
	_mm.visible_instance_count = _count
	for i in range(_count):
		var dirv: Vector3 = _vel[i].normalized()
		var up := Vector3.UP if absf(dirv.y) < 0.95 else Vector3.RIGHT
		var basis := Basis.looking_at(dirv, up)
		# CapsuleMesh runs along +Y; aim it down the velocity.
		basis = basis * Basis(Vector3.RIGHT, -PI / 2.0)
		_mm.set_instance_transform(i, Transform3D(basis, _pos[i]))
		var col := Color(0.45, 1.5, 2.6) if _team[i] == TEAM_PLAYER else Color(2.8, 0.7, 0.5)
		_mm.set_instance_color(i, col)
