class_name RingField
extends Node3D
## Streams REAL asteroid instances in a gas giant's equatorial ring so you can
## fly through it (the far flat disc is shaders/ring.gdshader). Parented to the
## body, so its local space is body-centred with the ring in the XZ plane.
##
## Placement is a WORLD-STABLE hash grid in ring (x,z) cells (seeded per cell),
## so instances don't reshuffle/pop as the camera moves — the same lesson as the
## surface scatter. Only a camera-centred patch is instanced; it refills when the
## camera moves far enough. The few LARGE asteroids are recorded for collision.

const UP := Vector3(0, 1, 0)

var inner := 0.0
var outer := 0.0
var thickness := 600.0
var spacing := 520.0          # metres between candidate asteroids
var patch := 11000.0          # camera-centred instanced radius (overlaps the disc fade)
var big_size := 130.0         # scale at/above which an asteroid is collidable

var _focus: Node3D = null
var _mmi: MultiMeshInstance3D
var _last_fill := Vector3(1e12, 0, 0)
var _big: Array = []          # [local_pos: Vector3, radius: float] for collision


func setup(p_inner: float, p_outer: float, p_focus: Node3D, mesh: Mesh,
		mat: Material) -> void:
	inner = p_inner
	outer = p_outer
	_focus = p_focus
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = mesh
	_mmi = MultiMeshInstance3D.new()
	_mmi.name = "RingAsteroids"
	_mmi.multimesh = mm
	_mmi.material_override = mat
	_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_mmi)


func set_focus(node: Node3D) -> void:
	_focus = node


func _process(_dt: float) -> void:
	if _focus == null:
		return
	var cam := to_local(_focus.global_position)
	# Far above/below or far outside the band: nothing to instance.
	var rad := Vector2(cam.x, cam.z).length()
	if absf(cam.y) > patch or rad < inner - patch or rad > outer + patch:
		if _mmi.multimesh.instance_count != 0:
			_mmi.multimesh.instance_count = 0
			_big.clear()
		_last_fill = Vector3(1e12, 0, 0)
		return
	if cam.distance_to(_last_fill) < patch * 0.25:
		return                          # only refill once the camera has moved
	_last_fill = cam
	_fill(cam)


func _fill(cam: Vector3) -> void:
	var xforms: Array = []
	var colors := PackedColorArray()
	var big: Array = []
	var rng := RandomNumberGenerator.new()
	var half := int(ceil(patch / spacing)) + 1
	var ic := floori(cam.x / spacing)
	var jc := floori(cam.z / spacing)
	var p2 := patch * patch
	for ci in range(ic - half, ic + half + 1):
		for cj in range(jc - half, jc + half + 1):
			rng.seed = hash([ci, cj, 7])
			var x := (float(ci) + rng.randf()) * spacing
			var z := (float(cj) + rng.randf()) * spacing
			var radial := sqrt(x * x + z * z)
			if radial < inner or radial > outer:
				continue
			var t := (radial - inner) / (outer - inner)
			if absf(t - 0.55) < 0.025 and rng.randf() < 0.85:
				continue                # Cassini gap, mostly empty
			var dx := x - cam.x
			var dz := z - cam.z
			if dx * dx + dz * dz > p2:
				continue
			if rng.randf() > 0.62:
				continue                # thin the field (clear lanes)
			var y := (rng.randf() - 0.5) * thickness
			var u := rng.randf()
			var sc := lerpf(8.0, 70.0, u * u)        # mostly small rubble
			if rng.randf() < 0.045:
				sc = rng.randf_range(big_size, 340.0) # rare boulders
			var pos := Vector3(x, y, z)
			var basis := Basis.from_euler(Vector3(
				rng.randf() * TAU, rng.randf() * TAU, rng.randf() * TAU)) * sc
			xforms.append(Transform3D(basis, pos))
			var g := rng.randf_range(0.32, 0.52)
			colors.append(Color(g, g * 0.92, g * 0.82))
			if sc >= big_size:
				big.append([pos, sc * 0.5])
	var mm := _mmi.multimesh
	mm.instance_count = xforms.size()
	for i in range(xforms.size()):
		mm.set_instance_transform(i, xforms[i])
		mm.set_instance_color(i, colors[i])
	_big = big


## If a sphere at `world_pos` (radius r) overlaps a big asteroid, return its
## world centre + radius for the ship to bounce off; else an empty dict.
func collide(world_pos: Vector3, r: float) -> Dictionary:
	var local := to_local(world_pos)
	for a in _big:
		var c: Vector3 = a[0]
		var ar: float = a[1]
		if local.distance_to(c) < ar + r:
			return {"center": to_global(c), "radius": ar}
	return {}
