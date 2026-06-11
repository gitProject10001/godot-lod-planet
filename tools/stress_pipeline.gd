extends SceneTree
## Standalone repro of the chunk build pipeline, with variants to isolate the
## crashing interaction. Builds chunks continuously: worker task -> mesh
## arrays -> call_deferred -> ArrayMesh commit -> MeshInstance3D add_child,
## freeing old instances to mimic LOD churn.
##
## godot --headless --path . --script tools/stress_pipeline.gd -- --variant=full
## Variants: full | nocommit (skip ArrayMesh) | nonode (mesh, no scene node)
##           nodefer (poll task instead of call_deferred) | nofree (never free)

const TARGET_BUILDS := 2000
const PARALLEL := 6

var variant := "full"
var gen: TerrainGenerator
var built := 0
var dispatched := 0
var in_flight := 0
var live_nodes: Array = []
var pending: Array = []           # [task_id, result_holder] for nodefer
var root3d: Node3D
var rng := RandomNumberGenerator.new()


func _init() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--variant="):
			variant = arg.get_slice("=", 1)
	print("[pipe] variant=", variant)
	gen = TerrainGenerator.new(PlanetConfig.new())
	rng.seed = 31337
	root3d = Node3D.new()
	root.add_child.call_deferred(root3d)


func _make_params() -> Dictionary:
	var depth := rng.randi_range(2, 7)
	var size := 1.0 / pow(2.0, depth)
	return {
		"face": rng.randi_range(0, 5),
		"ou": rng.randf_range(0.0, 1.0 - size),
		"ov": rng.randf_range(0.0, 1.0 - size),
		"size": size,
		"res": 32,
		"radius": 6000.0,
		"gen": gen,
	}


func _process(_dt: float) -> bool:
	if built >= TARGET_BUILDS:
		print("[pipe] DONE: ", built, " builds, no crash")
		quit(0)
		return false

	if variant == "nodefer":
		# Poll completed tasks on the main thread instead of call_deferred.
		var still: Array = []
		for entry in pending:
			if WorkerThreadPool.is_task_completed(entry[0]):
				WorkerThreadPool.wait_for_task_completion(entry[0])
				_commit(entry[1].pop_back())
				in_flight -= 1
			else:
				still.append(entry)
		pending = still

	while in_flight < PARALLEL and dispatched < TARGET_BUILDS:
		dispatched += 1
		in_flight += 1
		var params := _make_params()
		if variant == "nodefer":
			var holder: Array = []
			var tid := WorkerThreadPool.add_task(_task_poll.bind(params, holder))
			pending.append([tid, holder])
		else:
			WorkerThreadPool.add_task(_task_defer.bind(params))
	return false


func _task_defer(params: Dictionary) -> void:
	var result := ChunkMesher.build(params)
	_commit_deferred.call_deferred(result)


func _task_poll(params: Dictionary, holder: Array) -> void:
	holder.append(ChunkMesher.build(params))


func _commit_deferred(result: Dictionary) -> void:
	in_flight -= 1
	_commit(result)


func _commit(result: Dictionary) -> void:
	built += 1
	if built % 100 == 0:
		print("[pipe] built ", built, "  (nodes alive: ", live_nodes.size(), ")")
	if variant == "nocommit":
		return
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = result.verts
	arrays[Mesh.ARRAY_NORMAL] = result.norms
	arrays[Mesh.ARRAY_INDEX] = result.indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	if variant == "nonode":
		return
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	root3d.add_child(mi)
	live_nodes.append(mi)
	if variant != "nofree" and live_nodes.size() > 250:
		for k in range(120):
			var old: MeshInstance3D = live_nodes.pop_front()
			old.queue_free()
