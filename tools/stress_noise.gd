extends SceneTree
## Isolation repro for the access-violation crash: hammer TerrainGenerator
## height_at from the main thread alone, then concurrently from workers.
## Run: godot --headless --path . --script tools/stress_noise.gd

const N_SINGLE := 1_500_000
const N_THREAD := 700_000


func _init() -> void:
	var cfg := PlanetConfig.new()
	var gen := TerrainGenerator.new(cfg)

	print("[stress] phase 1: single-threaded ", N_SINGLE, " calls")
	var rng := RandomNumberGenerator.new()
	rng.seed = 99
	for i in range(N_SINGLE):
		var d := Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1),
			rng.randf_range(-1, 1)).normalized()
		gen.height_at(d)
		if i % 250_000 == 0:
			print("[stress]   single ", i)
	print("[stress] phase 1 OK")

	print("[stress] phase 2: 3 worker threads + main, concurrent")
	var tasks: Array[int] = []
	for t in range(3):
		tasks.append(WorkerThreadPool.add_task(_worker.bind(gen, 1000 + t)))
	var rng2 := RandomNumberGenerator.new()
	rng2.seed = 7
	for i in range(N_THREAD):
		var d := Vector3(rng2.randf_range(-1, 1), rng2.randf_range(-1, 1),
			rng2.randf_range(-1, 1)).normalized()
		gen.height_at(d)
		if i % 250_000 == 0:
			print("[stress]   main ", i)
	for tid in tasks:
		WorkerThreadPool.wait_for_task_completion(tid)
	print("[stress] phase 2 OK — no crash")
	quit(0)


func _worker(gen: TerrainGenerator, seed_v: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	for i in range(N_THREAD):
		var d := Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1),
			rng.randf_range(-1, 1)).normalized()
		gen.height_at(d)
	print("[stress]   worker ", seed_v, " done")
