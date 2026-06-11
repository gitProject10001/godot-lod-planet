extends SceneTree
## Diagnose near-field spikes: which height layer oscillates at metre scale?
## Run: godot --headless --path . --script tools/diag_terrain.gd

func _init() -> void:
	var patch: ErosionPatch = ResourceLoader.load(ErosionPatch.RUNTIME_PATH)
	var n := patch.grid_n

	# 1) Bake smoothness: neighbour diffs of the delta map (metres).
	var maxd := 0.0
	var sum := 0.0
	var big := 0
	for y in range(n):
		var row := y * n
		for x in range(n - 1):
			var d: float = absf(patch.delta[row + x + 1] - patch.delta[row + x])
			maxd = maxf(maxd, d)
			sum += d
			if d > 5.0:
				big += 1
	print("[diag] delta texel diffs: mean=%.2fm max=%.1fm  >5m count=%d/%d"
		% [sum / float(n * (n - 1)), maxd, big, n * (n - 1)])

	# 2) Transect roughness per layer: mean |second difference| at 1 m steps.
	var cfg := PlanetConfig.new()
	var gen_full := TerrainGenerator.new(cfg)            # patch + detail
	var gen_nodet := TerrainGenerator.new(cfg)           # patch only
	gen_nodet.include_detail = false
	var gen_base := TerrainGenerator.new(cfg, false)     # macro only
	gen_base.include_detail = false

	var c := patch.center
	var t1 := patch.t1
	# Pick a transect crossing mountainous ground: scan for high base h.
	var best_off := 200.0
	var best_h := -1e9
	for k in range(40):
		var off := 150.0 + 60.0 * float(k)
		var dir := _exp_map(c, t1, patch.t2, off, off * 0.4, cfg.radius)
		var hh := gen_base.height_at(dir)
		if hh > best_h:
			best_h = hh
			best_off = off
	print("[diag] transect at offset %.0fm, base h=%.0fm" % [best_off, best_h])

	for setup in [["FULL (patch+detail)", gen_full], ["PATCH only", gen_nodet],
			["MACRO only", gen_base]]:
		var g: TerrainGenerator = setup[1]
		var prev2 := 0.0
		var prev1 := 0.0
		var acc := 0.0
		var amax := 0.0
		var hmin := 1e9
		var hmax := -1e9
		for s in range(400):
			var dir := _exp_map(c, t1, patch.t2,
				best_off + float(s), best_off * 0.4, cfg.radius)
			var hh := g.height_at(dir)
			hmin = minf(hmin, hh)
			hmax = maxf(hmax, hh)
			if s >= 2:
				var sec: float = absf(hh - 2.0 * prev1 + prev2)
				acc += sec
				amax = maxf(amax, sec)
			prev2 = prev1
			prev1 = hh
		print("[diag] %-20s 2nd-diff mean=%.2fm max=%.2fm  range %.0f..%.0fm"
			% [setup[0], acc / 398.0, amax, hmin, hmax])
	quit(0)


static func _exp_map(c: Vector3, t1: Vector3, t2: Vector3, mx: float, my: float,
		radius: float) -> Vector3:
	var d := sqrt(mx * mx + my * my)
	if d < 1e-6:
		return c
	var th := d / radius
	var u := (t1 * (mx / d) + t2 * (my / d))
	return (c * cos(th) + u * sin(th)).normalized()
