@tool
class_name TerrainChunk
extends RefCounted
## One node of the planet's quadtree. Pure bookkeeping 窶・meshing happens in
## ChunkMesher on worker threads, scene-tree work happens in Planet.

enum State { EMPTY, QUEUED, BUILDING, READY }

var face: int
var depth: int
var ou: float
var ov: float
var size: float                    # fraction of the cube face edge
var size_m: float                  # approximate world-space edge length
var center_local: Vector3          # planet-local centre, on the terrain surface.
                                   # Fixed at creation: the LOD metric must be
                                   # stable or split/merge decisions oscillate.
var state: int = State.EMPTY
var dropped: bool = false          # set when the subtree is trimmed
var mesh_instance: MeshInstance3D = null
var children: Array = []           # 4 TerrainChunk or empty


func _init(p_face: int, p_depth: int, p_ou: float, p_ov: float, p_size: float,
		gen: TerrainGenerator) -> void:
	face = p_face
	depth = p_depth
	ou = p_ou
	ov = p_ov
	size = p_size
	size_m = size * gen.radius * 1.57
	var f: Array = ChunkMesher.FACES[face]
	var cu := ou + size * 0.5
	var cv := ov + size * 0.5
	var fn: Vector3 = f[0]
	var ft: Vector3 = f[1]
	var fb: Vector3 = f[2]
	var dir := (fn + ft * (cu * 2.0 - 1.0) + fb * (cv * 2.0 - 1.0)).normalized()
	center_local = dir * (gen.radius + gen.height_at(dir))


func make_children(gen: TerrainGenerator) -> void:
	if not children.is_empty():
		return
	var h := size * 0.5
	for q in range(4):
		var cu := ou + h * float(q & 1)
		var cv := ov + h * float(q >> 1)
		children.append(TerrainChunk.new(face, depth + 1, cu, cv, h, gen))


func all_children_ready() -> bool:
	if children.is_empty():
		return false
	for c in children:
		if c.state != State.READY:
			return false
	return true


func set_visible(vis: bool) -> void:
	if mesh_instance != null:
		mesh_instance.visible = vis


## Recursively hide and drop everything below this chunk.
func trim_descendants() -> void:
	for c in children:
		c.trim_descendants()
		c.dropped = true
		c.set_visible(false)
		if c.mesh_instance != null:
			c.mesh_instance.queue_free()
			c.mesh_instance = null
		c.state = State.EMPTY
	children.clear()


func hide_subtree() -> void:
	set_visible(false)
	for c in children:
		c.hide_subtree()
