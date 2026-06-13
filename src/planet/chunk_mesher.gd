@tool
class_name ChunkMesher
extends RefCounted
## Builds one cube-sphere terrain chunk as raw mesh arrays.
## Runs entirely on worker threads: only touches PackedArrays and the
## (read-only, thread-safe) TerrainGenerator. The ArrayMesh itself is
## committed on the main thread by Planet.
##
## Crack handling: every chunk gets a skirt 窶・its border ring duplicated and
## pushed toward the planet centre 窶・so neighbouring chunks at different LOD
## levels never show holes. Normals are computed from a height grid that
## includes a one-sample border, so lighting is continuous across chunks.

# Cube face frames: [normal, tangent(u), bitangent(v)] with t x b = n.
const FACES := [
	[Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0)],
	[Vector3(-1, 0, 0), Vector3(0, 0, 1), Vector3(0, 1, 0)],
	[Vector3(0, 1, 0), Vector3(1, 0, 0), Vector3(0, 0, -1)],
	[Vector3(0, -1, 0), Vector3(1, 0, 0), Vector3(0, 0, 1)],
	[Vector3(0, 0, 1), Vector3(1, 0, 0), Vector3(0, 1, 0)],
	[Vector3(0, 0, -1), Vector3(-1, 0, 0), Vector3(0, 1, 0)],
]


## WorkerThreadPool entry point: appends the result to `holder`, which the
## dispatcher reads back on the main thread after wait_for_task_completion.
static func build_into(params: Dictionary, holder: Array) -> void:
	holder.append(build(params))


## params: face(int), ou, ov, size(frac of face), res(int), radius, gen.
## Returns {"verts", "norms", "indices", "center", "size_m"}.
static func build(params: Dictionary) -> Dictionary:
	var face: Array = FACES[params.face]
	var fn: Vector3 = face[0]
	var ft: Vector3 = face[1]
	var fb: Vector3 = face[2]
	var ou: float = params.ou
	var ov: float = params.ov
	var size: float = params.size
	var res: int = params.res
	var radius: float = params.radius
	var gen: TerrainGenerator = params.gen

	var step := size / float(res)
	var hres := res + 3                       # vertex grid + 1 border each side
	# Vertex spacing in metres: the generator fades out frequencies this
	# chunk cannot represent (anti-aliasing for procedural detail).
	var spacing: float = params.get("spacing", 0.0)
	var pts := PackedVector3Array()
	pts.resize(hres * hres)

	# Height/position grid including border ring (border may sample past the
	# cube face edge; normalize() wraps it onto the neighbouring face region,
	# and height is a pure function of direction, so borders always match).
	var repaired := 0
	for j in range(hres):
		var v := ov + float(j - 1) * step
		var bv := fb * (v * 2.0 - 1.0)
		var row := j * hres
		for i in range(hres):
			var u := ou + float(i - 1) * step
			var dir := (fn + ft * (u * 2.0 - 1.0) + bv).normalized()
			var h := gen.height_at(dir, spacing)
			# Belt-and-braces vertex validation: a corrupt height (engine
			# race, NaN, anything) must never reach the GPU.
			if not is_finite(h) or absf(h) > 1500.0:
				h = 0.0
				repaired += 1
			pts[row + i] = dir * (radius + h)
	if repaired > 0:
		print("[mesher] WARNING repaired %d corrupt heights in chunk f%d ou=%.4f ov=%.4f size=%.5f"
			% [repaired, params.face, params.ou, params.ov, params.size])

	var n_main := (res + 1) * (res + 1)
	var n_skirt := (res + 1) * 4
	var verts := PackedVector3Array()
	verts.resize(n_main + n_skirt)
	var norms := PackedVector3Array()
	norms.resize(n_main + n_skirt)

	# Main grid vertices + central-difference normals.
	for j in range(res + 1):
		var row := (j + 1) * hres
		var vrow := j * (res + 1)
		for i in range(res + 1):
			var idx := row + i + 1
			var p := pts[idx]
			verts[vrow + i] = p
			var du := pts[idx + 1] - pts[idx - 1]
			var dv := pts[idx + hres] - pts[idx - hres]
			var n := du.cross(dv)
			var nl := n.length()
			if nl > 1e-9:
				n /= nl
			else:
				n = p.normalized()
			if n.dot(p) < 0.0:
				n = -n
			norms[vrow + i] = n

	# Skirt vertices: copies of the border ring sunk toward the planet centre.
	var skirt_len := maxf(6.0, size * radius * 1.57 * 0.05)
	var edge_ids: Array[PackedInt32Array] = _border_indices(res)
	var sv := n_main
	var skirt_map := {}
	for edge in edge_ids:
		for vid in edge:
			var p: Vector3 = verts[vid]
			verts[sv] = p - p.normalized() * skirt_len
			norms[sv] = norms[vid]
			skirt_map[vid] = sv
			sv += 1

	# Indices. Godot front faces wind clockwise seen from outside.
	var indices := PackedInt32Array()
	indices.resize(res * res * 6)
	var k := 0
	for j in range(res):
		for i in range(res):
			var a := j * (res + 1) + i
			var b := a + 1
			var c := a + (res + 1)
			var d := c + 1
			indices[k] = a; indices[k + 1] = c; indices[k + 2] = b
			indices[k + 3] = b; indices[k + 4] = c; indices[k + 5] = d
			k += 6

	# Skirt quads, both windings (orientation differs per edge; the strips are
	# tiny and almost never seen, double-siding them is the robust choice).
	for edge in edge_ids:
		for e in range(edge.size() - 1):
			var m0: int = edge[e]
			var m1: int = edge[e + 1]
			var s0: int = skirt_map[m0]
			var s1: int = skirt_map[m1]
			indices.append_array(PackedInt32Array([
				m0, s0, m1, m1, s0, s1,
				m0, m1, s0, s0, m1, s1,
			]))

	var cu := ou + size * 0.5
	var cv := ov + size * 0.5
	var cdir := (fn + ft * (cu * 2.0 - 1.0) + fb * (cv * 2.0 - 1.0)).normalized()
	var result := {
		"verts": verts,
		"norms": norms,
		"indices": indices,
		"center": cdir * (radius + gen.height_at(cdir)),
		"size_m": size * radius * 1.57,
	}
	# Surface scatter (grass/rocks/boulders) — same thread, same pure gen.
	if params.get("scatter", false):
		result["scatter"] = ScatterBuilder.build(params.face, ou, ov, size,
			params.depth, gen, params.settings, params.scatter_scale)
	return result


static func _border_indices(res: int) -> Array[PackedInt32Array]:
	var bottom := PackedInt32Array()
	var top := PackedInt32Array()
	var left := PackedInt32Array()
	var right := PackedInt32Array()
	for i in range(res + 1):
		bottom.append(i)
		top.append(res * (res + 1) + i)
		left.append(i * (res + 1))
		right.append(i * (res + 1) + res)
	return [bottom, top, left, right]
