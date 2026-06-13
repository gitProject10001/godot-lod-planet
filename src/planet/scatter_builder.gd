@tool
class_name ScatterBuilder
extends RefCounted
## Thread-safe surface-scatter placement. Runs on the same worker thread as
## ChunkMesher, touching only the pure TerrainGenerator (height_at /
## litho_zone) — so it never blocks the main thread. Produces, per scatter
## type, a list of instance Transform3Ds (planet-local) + colours that Planet
## turns into a MultiMesh parented to the chunk's mesh_instance.
##
## Placement mirrors the terrain shader's biomes: grass on gentle vegetated
## ground, rocks/pebbles on slopes & lithology zones, boulders sparse on rocky
## ground — never on water or snow caps.

const UP := Vector3(0, 1, 0)


## params from Planet: face, ou, ov, size, depth, gen, settings, scale.
## Returns {"layers": [ {kind, xforms:Array[Transform3D], colors:PackedColorArray} ]}.
static func build(face: int, ou: float, ov: float, size: float, depth: int,
		gen: TerrainGenerator, settings: ScatterSettings, scale: float) -> Dictionary:
	var f: Array = ChunkMesher.FACES[face]
	var fn: Vector3 = f[0]
	var ft: Vector3 = f[1]
	var fb: Vector3 = f[2]
	var radius := gen.radius
	var layers: Array = []

	for st in settings.types:
		var t: ScatterType = st
		if not t.enabled or depth < t.min_depth:
			continue
		# Area-scaled count: constant ground density across LOD levels, so a
		# chunk splitting into 4 keeps the same total (no density popping).
		var area_ratio := pow(0.25, float(depth - t.min_depth))
		var count := int(round(t.density * settings.density_scale * scale * area_ratio))
		if count <= 0:
			continue

		var rng := RandomNumberGenerator.new()
		rng.seed = hash([face, int(ou * 100000.0), int(ov * 100000.0), t.kind])
		var xforms: Array = []
		var colors := PackedColorArray()

		for i in range(count):
			var u := ou + rng.randf() * size
			var v := ov + rng.randf() * size
			var dir := (fn + ft * (u * 2.0 - 1.0) + fb * (v * 2.0 - 1.0)).normalized()
			var h := gen.height_at(dir)
			if h < 0.6:
				continue                       # water / waterline
			var slope := _slope(gen, dir, h, radius)
			var litho := gen.litho_zone(dir)
			if not _accepts(t.kind, h, slope, litho, rng):
				continue

			var sc := lerpf(t.size.x, t.size.y, rng.randf())
			var pos := dir * (radius + h)
			var basis: Basis
			if t.kind == ScatterType.Kind.GRASS:
				basis = _upright_basis(dir, rng.randf() * TAU) * sc
			else:
				# Rocks/boulders tumble and sink slightly into the ground.
				basis = Basis.from_euler(Vector3(
					rng.randf() * TAU, rng.randf() * TAU, rng.randf() * TAU)) * sc
				pos -= dir * sc * 0.25
			xforms.append(Transform3D(basis, pos))
			colors.append(_jitter(t.color, t.color_jitter, rng))

		if not xforms.is_empty():
			layers.append({"kind": t.kind, "xforms": xforms, "colors": colors})

	return {"layers": layers}


## Gradient-magnitude slope proxy (tan of the slope angle), 2 extra height
## taps reusing the candidate height — cheaper than a full surface_normal.
static func _slope(gen: TerrainGenerator, dir: Vector3, h0: float, radius: float) -> float:
	var t := dir.cross(UP)
	if t.length_squared() < 1e-6:
		t = dir.cross(Vector3.RIGHT)
	t = t.normalized()
	var b := dir.cross(t)
	var e := 2.0 / radius
	var ht := gen.height_at((dir + t * e).normalized())
	var hb := gen.height_at((dir + b * e).normalized())
	var run := e * radius
	return Vector2(ht - h0, hb - h0).length() / run


static func _accepts(kind: int, h: float, slope: float, litho: float,
		rng: RandomNumberGenerator) -> bool:
	match kind:
		ScatterType.Kind.GRASS:
			return h >= 2.0 and h <= 175.0 and slope < 0.55 and rng.randf() < 0.85
		ScatterType.Kind.ROCK:
			return h >= 1.0 and h < 300.0 and (slope > 0.30 or litho > 0.3)
		ScatterType.Kind.BOULDER:
			return h >= 2.0 and h < 320.0 and (slope > 0.18 and slope < 1.4 or litho > 0.4)
	return false


## Basis with +Y along the surface normal (approximated by the radial dir),
## rotated by a random yaw — plants grass upright on slopes.
static func _upright_basis(dir: Vector3, yaw: float) -> Basis:
	var t := dir.cross(UP)
	if t.length_squared() < 1e-6:
		t = dir.cross(Vector3.RIGHT)
	t = t.normalized().rotated(dir, yaw)
	return Basis(t, dir, t.cross(dir))


static func _jitter(c: Color, amt: float, rng: RandomNumberGenerator) -> Color:
	var f := 1.0 + rng.randf_range(-amt, amt)
	return Color(clampf(c.r * f, 0.0, 1.0), clampf(c.g * f, 0.0, 1.0),
		clampf(c.b * f, 0.0, 1.0), 1.0)
