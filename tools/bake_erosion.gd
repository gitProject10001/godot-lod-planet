extends SceneTree
## Offline droplet hydraulic-erosion bake (run once, commit the .res):
##   godot --headless --path . --script tools/bake_erosion.gd -- --droplets=120000
##
## The droplet model: rain a particle on the heightfield; it accelerates
## downhill (inertia-blended with the gradient), picks up sediment while it
## is fast and under-capacity (erosion), drops it when it slows or flattens
## out (deposition), and evaporates away. Droplets run SEQUENTIALLY so each
## one sees the carving of all previous ones — that reinforcement is what
## grows connected dendritic channel networks instead of isolated scratches.
##
## Outputs ErosionPatch (height delta + flow/deposit/erosion/mask maps) to
## res://data/erosion_patch.res, consumed by TerrainGenerator and the
## terrain shader.

# --- simulation parameters (heights normalized 0..1, positions in cells) ---
const INERTIA := 0.08
const CAPACITY_F := 2.5
const MIN_CAP := 0.01
const ERODE_SPEED := 0.15
const DEPOSIT_SPEED := 0.30
const EVAPORATE := 0.012
const GRAVITY := 4.0
const MAX_LIFE := 36
const BRUSH_RADIUS := 2
const MAX_ERODE_STEP := 0.0025 # per droplet visit (~2 m): total erosion is
                               # then governed by droplet count, not by
                               # slamming into a depth clamp
# Stability caps: sequential droplets reinforce channels (that's the point),
# but on terrain with pre-existing sharp canyons the feedback loop
# (deeper -> steeper -> more capacity) runs away without bounds.
const MAX_SPEED := 6.0
const MAX_CAPACITY := 0.35
const MAX_DEEPEN := 0.13       # shallow gorges only: thermal diffusion needs
                               # ~(depth/talus)^2/2 iterations to relax a
                               # wall, so deep narrow channels at this texel
                               # size survive as blade towers. Only safe
                               # alongside MAX_ERODE_STEP — with uncapped
                               # per-step erosion this floor saturates the
                               # map into clamp pits.
const MAX_RAISE := 0.08        # deposition ceiling: droplets dying in the
                               # same minima otherwise stack 200 m towers

const TALUS_SOFT_DEG := 34.0   # loose debris: slumps into smooth scree fans
const TALUS_HARD_DEG := 62.0   # exposed bedrock (lithology zones): holds
                               # cliff bands and sharp aretes — the material
                               # they shed builds the fans below them
const THERMAL_K := 0.5

var grid_n := 384
var extent := 3000.0           # half-size, metres (6 km patch)
var droplets := 120000
var thermal_iters := 30
var time_test := 0
var center_mode := "spawn"     # spawn | peak (tallest mountain on the planet)
var out_path := ErosionPatch.RUNTIME_PATH


func _init() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--droplets="):
			droplets = int(arg.get_slice("=", 1))
		elif arg.begins_with("--grid="):
			grid_n = int(arg.get_slice("=", 1))
		elif arg.begins_with("--extent="):
			extent = float(arg.get_slice("=", 1))
		elif arg.begins_with("--thermal="):
			thermal_iters = int(arg.get_slice("=", 1))
		elif arg.begins_with("--time-test="):
			time_test = int(arg.get_slice("=", 1))
		elif arg.begins_with("--center="):
			center_mode = arg.get_slice("=", 1)
		elif arg.begins_with("--out="):
			out_path = arg.get_slice("=", 1)

	var cfg := PlanetConfig.new()
	var gen := TerrainGenerator.new(cfg, false)   # no patch: bake from base terrain
	gen.include_detail = false                    # droplets see the smooth macro surface
	var center: Vector3
	if center_mode == "peak":
		# Tallest mountain on the planet: erode the big ranges too.
		var best_h := -1e9
		center = Vector3.UP
		for k in range(4000):
			var t := float(k) / 4000.0
			var inc := acos(1.0 - 2.0 * t)
			var az := TAU * 0.61803398875 * float(k)
			var d := Vector3(sin(inc) * cos(az), cos(inc), sin(inc) * sin(az))
			var hh := gen.height_at(d)
			if hh > best_h:
				best_h = hh
				center = d
		print("[bake] peak center, h=%.0fm" % best_h)
	else:
		center = gen.find_spawn_site()
	var t1 := center.cross(Vector3.UP).normalized()
	var t2 := center.cross(t1).normalized()
	print("[bake] patch center ", center, "  grid ", grid_n, "  extent ", extent)

	# --- base height grid via the exponential map (threaded rows) ---
	# Each task fills its own holder (PackedFloat32Array writes from threads
	# would trigger copy-on-write on a shared buffer and be lost); the main
	# thread concatenates them in dispatch order after waiting.
	var n := grid_n
	var t_start := Time.get_ticks_msec()
	var rows_per_task := 16
	var flights: Array = []
	var row0 := 0
	while row0 < n:
		var count := mini(rows_per_task, n - row0)
		var holder: Array = []
		var tid := WorkerThreadPool.add_task(
			_fill_rows.bind(row0, count, n, extent, gen, center, t1, t2, holder))
		flights.append([tid, holder])
		row0 += count
	var heights := PackedFloat32Array()
	var litho := PackedFloat32Array()
	for f in flights:
		WorkerThreadPool.wait_for_task_completion(f[0])
		heights.append_array(f[1][0])
		litho.append_array(f[1][1])
	print("[bake] base grid in %.1fs" % ((Time.get_ticks_msec() - t_start) / 1000.0))

	# Normalize heights to 0..1 (classic parameter space).
	var hmin := 1e9
	var hmax := -1e9
	for i in range(n * n):
		hmin = minf(hmin, heights[i])
		hmax = maxf(hmax, heights[i])
	var hrange := maxf(hmax - hmin, 1.0)
	var h := PackedFloat32Array()
	h.resize(n * n)
	for i in range(n * n):
		h[i] = (heights[i] - hmin) / hrange
	var h0 := h.duplicate()

	# --- precomputed erosion brush (radius BRUSH_RADIUS, normalized) ---
	var b_off := PackedInt32Array()
	var b_w := PackedFloat32Array()
	var wsum := 0.0
	for dy in range(-BRUSH_RADIUS, BRUSH_RADIUS + 1):
		for dx in range(-BRUSH_RADIUS, BRUSH_RADIUS + 1):
			var d := sqrt(float(dx * dx + dy * dy))
			if d <= float(BRUSH_RADIUS):
				b_off.append(dy * n + dx)
				var w := 1.0 - d / float(BRUSH_RADIUS + 1)
				b_w.append(w)
				wsum += w
	for i in range(b_w.size()):
		b_w[i] /= wsum
	var n_brush := b_off.size()

	var flow := PackedFloat32Array()
	flow.resize(n * n)
	var dep := PackedFloat32Array()
	dep.resize(n * n)
	var ero := PackedFloat32Array()
	ero.resize(n * n)

	# --- erosion passes: hydraulic carves, thermal relaxes over-steep
	# slopes to the angle of repose (talus aprons, no needle peaks), then a
	# second hydraulic pass re-cuts channels through the relaxed material.
	var count_d := time_test if time_test > 0 else droplets
	var phase_drops := [int(count_d * 0.6), count_d - int(count_d * 0.6)]
	var phase_thermal := [thermal_iters >> 1, thermal_iters - (thermal_iters >> 1)]
	if time_test > 0:
		phase_drops = [time_test, 0]
		phase_thermal = [0, 0]
	var cell_m := 2.0 * extent / float(n - 1)
	# Two-material angle of repose: hard bedrock (lithology zones on high
	# ground, matching the in-game crag gate) holds cliffs; soft ground
	# slumps. The shed material accumulating below the hard cells IS the
	# scree fan / landslide apron.
	var t_soft := tan(deg_to_rad(TALUS_SOFT_DEG)) * cell_m / hrange
	var t_hard := tan(deg_to_rad(TALUS_HARD_DEG)) * cell_m / hrange
	var talus_cell := PackedFloat32Array()
	talus_cell.resize(n * n)
	for i in range(n * n):
		var hard := litho[i] * smoothstep(0.25, 0.55, h[i])
		talus_cell[i] = lerpf(t_soft, t_hard, hard)
	var rng := RandomNumberGenerator.new()
	rng.seed = 20260610
	t_start = Time.get_ticks_msec()
	var margin := float(BRUSH_RADIUS + 2)

	for phase in range(2):
		for drop in range(phase_drops[phase]):
			var px := rng.randf_range(margin, float(n) - 1.0 - margin)
			var py := rng.randf_range(margin, float(n) - 1.0 - margin)
			var dirx := 0.0
			var diry := 0.0
			var speed := 1.0
			var water := 1.0
			var sediment := 0.0

			for life in range(MAX_LIFE):
				var xi := int(px)
				var yi := int(py)
				var fx := px - float(xi)
				var fy := py - float(yi)
				var i00 := yi * n + xi
				var h00 := h[i00]
				var h10 := h[i00 + 1]
				var h01 := h[i00 + n]
				var h11 := h[i00 + n + 1]
				var gx := (h10 - h00) * (1.0 - fy) + (h11 - h01) * fy
				var gy := (h01 - h00) * (1.0 - fx) + (h11 - h10) * fx
				var old_h := h00 * (1.0 - fx) * (1.0 - fy) + h10 * fx * (1.0 - fy) \
					+ h01 * (1.0 - fx) * fy + h11 * fx * fy

				dirx = dirx * INERTIA - gx * (1.0 - INERTIA)
				diry = diry * INERTIA - gy * (1.0 - INERTIA)
				var dlen := sqrt(dirx * dirx + diry * diry)
				if dlen < 1e-8:
					break
				dirx /= dlen
				diry /= dlen
				px += dirx
				py += diry
				if px < margin or py < margin or px > float(n) - 1.0 - margin \
						or py > float(n) - 1.0 - margin:
					break

				var nxi := int(px)
				var nyi := int(py)
				var nfx := px - float(nxi)
				var nfy := py - float(nyi)
				var j00 := nyi * n + nxi
				var new_h := h[j00] * (1.0 - nfx) * (1.0 - nfy) + h[j00 + 1] * nfx * (1.0 - nfy) \
					+ h[j00 + n] * (1.0 - nfx) * nfy + h[j00 + n + 1] * nfx * nfy
				var dh := new_h - old_h

				var capacity := minf(maxf(-dh, MIN_CAP) * speed * water * CAPACITY_F, MAX_CAPACITY)
				if sediment > capacity or dh > 0.0:
					var amount: float
					if dh > 0.0:
						amount = minf(dh, sediment)
					else:
						amount = (sediment - capacity) * DEPOSIT_SPEED
					sediment -= amount
					# Deposit through the smoothing brush (point deposits
					# stack into towers), capped above the original ground.
					for k in range(n_brush):
						var bi2 := i00 + b_off[k]
						var d2 := amount * b_w[k]
						if h[bi2] < h0[bi2] + MAX_RAISE:
							h[bi2] += d2
					dep[i00] += amount
				else:
					var amount2 := minf(minf((capacity - sediment) * ERODE_SPEED, -dh),
						MAX_ERODE_STEP)
					var actually_eroded := 0.0
					for k in range(n_brush):
						var bi := i00 + b_off[k]
						# Per-cell deepening floor stops the runaway.
						var e := minf(amount2 * b_w[k], h[bi] - (h0[bi] - MAX_DEEPEN))
						if e > 0.0:
							h[bi] -= e
							actually_eroded += e
					sediment += actually_eroded
					ero[i00] += actually_eroded

				speed = minf(sqrt(maxf(speed * speed + dh * -GRAVITY, 0.0)), MAX_SPEED)
				water *= (1.0 - EVAPORATE)
				flow[j00] += water

		# --- thermal relaxation (talus creep): cells steeper than the angle
		# of repose shed material downhill. Transfers are accumulated in a
		# buffer and applied after each full sweep, distributed over ALL
		# over-steep neighbours including diagonals — the naive variant
		# (steepest-of-4, updated in-scan) checkerboards diagonal slopes
		# into texel-scale sawtooth spikes.
		var t_th := Time.get_ticks_msec()
		if phase_thermal[phase] > 0:
			var dbuf := PackedFloat32Array()
			dbuf.resize(n * n)
			var n_off := PackedInt32Array([
				-1, 1, -n, n, -n - 1, -n + 1, n - 1, n + 1])
			for it in range(phase_thermal[phase]):
				dbuf.fill(0.0)
				for y in range(1, n - 1):
					var row := y * n
					for x in range(1, n - 1):
						var i := row + x
						var hc := h[i]
						var tal: float = talus_cell[i]
						var tal_d := tal * 1.41421356
						var total := 0.0
						var maxex := 0.0
						for k2 in range(8):
							var ex := hc - h[i + n_off[k2]] - (tal if k2 < 4 else tal_d)
							if ex > 0.0:
								total += ex
								if ex > maxex:
									maxex = ex
						if total <= 0.0:
							continue
						var amt := maxex * THERMAL_K * 0.5
						dbuf[i] -= amt
						for k2 in range(8):
							var ex2 := hc - h[i + n_off[k2]] - (tal if k2 < 4 else tal_d)
							if ex2 > 0.0:
								var share := amt * ex2 / total
								dbuf[i + n_off[k2]] += share
								# Record scree so the shader can paint the fans.
								dep[i + n_off[k2]] += share * 0.15
				for i2 in range(n * n):
					h[i2] += dbuf[i2]
			print("[bake] thermal phase %d: %d iters in %.1fs" % [phase,
				phase_thermal[phase], (Time.get_ticks_msec() - t_th) / 1000.0])

	var dt := (Time.get_ticks_msec() - t_start) / 1000.0
	print("[bake] %d droplets + %d thermal iters in %.1fs" % [count_d, thermal_iters, dt])

	# --- D8 flow routing with priority-flood pit filling -----------------
	# Droplets only travel ~400 m before evaporating, so their flow map is
	# local trickles. Real rivers are ACCUMULATION: every cell's rain routed
	# downhill, merging into ever larger channels until the sea (dendritic
	# networks; headwater/transfer/depositional zones emerge on their own).
	# Radix priority-flood: process cells lowest-first from the borders;
	# a cell's fill level = max(its own, the lowest barrier on its way out),
	# and the pop sequence gives a strict drainage order across flats.
	t_start = Time.get_ticks_msec()
	var levels := 4096
	var lev := PackedInt32Array()
	lev.resize(n * n)
	for i in range(n * n):
		lev[i] = clampi(int(h[i] * float(levels - 1)), 0, levels - 1)
	var visited := PackedByteArray()
	visited.resize(n * n)
	var buckets: Array = []
	for l in range(levels):
		buckets.append(PackedInt32Array())
	for x in range(n):
		buckets[lev[x]].append(x)
		buckets[lev[(n - 1) * n + x]].append((n - 1) * n + x)
	for y in range(1, n - 1):
		buckets[lev[y * n]].append(y * n)
		buckets[lev[y * n + n - 1]].append(y * n + n - 1)
	var pop_seq := PackedInt32Array()
	pop_seq.resize(n * n)
	var fill_lev := PackedInt32Array()
	fill_lev.resize(n * n)
	var pops := 0
	var n_dx := PackedInt32Array([-1, 1, 0, 0, -1, 1, -1, 1])
	var n_dy := PackedInt32Array([0, 0, -1, 1, -1, -1, 1, 1])
	for l in range(levels):
		var bucket: PackedInt32Array = buckets[l]
		var bi := 0
		while bi < bucket.size():
			var i: int = bucket[bi]
			bi += 1
			if visited[i] == 1:
				continue
			visited[i] = 1
			fill_lev[i] = l
			pop_seq[pops] = i
			pops += 1
			var cx := i % n
			var cy := i / n
			for k in range(8):
				var nx := cx + n_dx[k]
				var ny := cy + n_dy[k]
				if nx < 0 or ny < 0 or nx >= n or ny >= n:
					continue
				var j := ny * n + nx
				if visited[j] == 0:
					var jl := maxi(lev[j], l)
					buckets[jl].append(j)
		buckets[l] = PackedInt32Array()  # release memory as we go

	# Accumulate downhill: walk the pop order REVERSED (highest fill level,
	# latest-visited first); each cell drains to its steepest neighbour that
	# is strictly earlier in the flood order.
	var pop_rank := PackedInt32Array()
	pop_rank.resize(n * n)
	for s in range(pops):
		pop_rank[pop_seq[s]] = s
	var acc := PackedFloat32Array()
	acc.resize(n * n)
	acc.fill(1.0)
	for s in range(pops - 1, -1, -1):
		var i := pop_seq[s]
		var cx := i % n
		var cy := i / n
		var best_j := -1
		var best_drop := -1e9
		for k in range(8):
			var nx := cx + n_dx[k]
			var ny := cy + n_dy[k]
			if nx < 0 or ny < 0 or nx >= n or ny >= n:
				continue
			var j := ny * n + nx
			if pop_rank[j] < s:
				var drop := h[i] - h[j]
				if fill_lev[j] < fill_lev[i]:
					drop += 1.0   # prefer genuinely lower ground
				if drop > best_drop:
					best_drop = drop
					best_j = j
		if best_j >= 0:
			acc[best_j] += acc[i]

	# The accumulation IS the new flow field (raw; the pack stage's
	# mean-relative log normalization handles the power-law distribution).
	# Also incise the big channels so rivers sit in real beds.
	var amax := 0.0
	for i in range(n * n):
		amax = maxf(amax, acc[i])
	var c_lo := log(1.0 + 40.0)
	var c_hi := log(1.0 + amax * 0.25)
	for i in range(n * n):
		flow[i] = acc[i]
		var cn := clampf((log(1.0 + acc[i]) - c_lo) / maxf(c_hi - c_lo, 1e-4), 0.0, 1.0)
		h[i] -= cn * cn * (12.0 / hrange)
	print("[bake] D8 flow routing in %.1fs (max drainage %d cells)"
		% [(Time.get_ticks_msec() - t_start) / 1000.0, int(amax)])

	# --- Floodplains: broad, nearly level valleys around big rivers ------
	# Build a "plain level" field by outward min-dilation from strong
	# channels (each step a cell may adopt a neighbour's plain level plus a
	# gentle rise), then relax terrain down toward it. Plain width emerges
	# from iterations x rise; strength fades with distance, so the plains
	# blend back into the hillsides.
	t_start = Time.get_ticks_msec()
	var plain := PackedFloat32Array()
	plain.resize(n * n)
	var pstr := PackedFloat32Array()
	pstr.resize(n * n)
	var rise := 0.8 / hrange
	var seeded := 0
	for i in range(n * n):
		var cn2 := clampf((log(1.0 + acc[i]) - c_lo) / maxf(c_hi - c_lo, 1e-4), 0.0, 1.0)
		if cn2 > 0.22:
			plain[i] = h[i] + 1.0 / hrange
			pstr[i] = clampf((cn2 - 0.22) / 0.5, 0.0, 1.0)
			seeded += 1
		else:
			plain[i] = 1e9
			pstr[i] = 0.0
	for k3 in range(6):
		for y in range(1, n - 1):
			var row := y * n
			for x in range(1, n - 1):
				var i := row + x
				var cand: float = plain[i - 1]
				var cs: float = pstr[i - 1]
				if plain[i + 1] < cand:
					cand = plain[i + 1]
					cs = pstr[i + 1]
				if plain[i - n] < cand:
					cand = plain[i - n]
					cs = pstr[i - n]
				if plain[i + n] < cand:
					cand = plain[i + n]
					cs = pstr[i + n]
				cand += rise
				if cand < plain[i]:
					plain[i] = cand
					pstr[i] = maxf(pstr[i], cs * 0.84)
	var plained := 0
	for i in range(n * n):
		if pstr[i] > 0.01 and h[i] > plain[i]:
			h[i] = lerpf(h[i], plain[i], pstr[i] * 0.85)
			plained += 1
	print("[bake] floodplains in %.1fs (%d seeds, %d cells lowered)"
		% [(Time.get_ticks_msec() - t_start) / 1000.0, seeded, plained])
	if time_test > 0:
		print("[bake] time-test only, exiting")
		quit(0)
		return

	# --- pack the patch: metres delta, edge fade, normalized maps ---
	var patch := ErosionPatch.new()
	patch.grid_n = n
	patch.extent_m = extent
	patch.center = center
	patch.t1 = t1
	patch.t2 = t2

	var delta := PackedFloat32Array()
	delta.resize(n * n)
	var mask := PackedFloat32Array()
	mask.resize(n * n)
	var fmax := 0.0
	var fsum := 0.0
	var dmax := 1e-6
	var emax := 1e-6
	for i in range(n * n):
		fmax = maxf(fmax, flow[i])
		fsum += flow[i]
		dmax = maxf(dmax, dep[i])
		emax = maxf(emax, ero[i])
	# Streams are cells whose accumulation stands WELL above the mean —
	# normalizing against the max alone marks half the map as river.
	var fmean := fsum / float(n * n)
	var lo := log(1.0 + fmean * 3.0)
	var hi := log(1.0 + fmax * 0.35)

	# Dilate the raw flow field (3x3 max, slightly damped) so rivers are
	# 2-3 texels wide and survive bilinear sampling — single-texel lines
	# all but vanish at gameplay distances.
	var fdil := flow.duplicate()
	for y in range(1, n - 1):
		var row := y * n
		for x in range(1, n - 1):
			var i := row + x
			var mx2 := flow[i]
			mx2 = maxf(mx2, maxf(flow[i - 1], flow[i + 1]))
			mx2 = maxf(mx2, maxf(flow[i - n], flow[i + n]))
			mx2 = maxf(mx2, maxf(flow[i - n - 1], flow[i - n + 1]))
			mx2 = maxf(mx2, maxf(flow[i + n - 1], flow[i + n + 1]))
			fdil[i] = maxf(flow[i], mx2 * 0.82)
	flow = fdil
	# One smoothing pass so channels read as connected lines, not dots.
	var fblur := flow.duplicate()
	for y in range(1, n - 1):
		var row := y * n
		for x in range(1, n - 1):
			var i := row + x
			fblur[i] = flow[i] * 0.4 + (flow[i - 1] + flow[i + 1]
				+ flow[i - n] + flow[i + n]) * 0.15
	flow = fblur
	for y in range(n):
		for x in range(n):
			var i := y * n + x
			# Radial-ish edge fade over the outer 15%.
			var ex := minf(float(x), float(n - 1 - x)) / float(n) / 0.15
			var ey := minf(float(y), float(n - 1 - y)) / float(n) / 0.15
			var fade: float = clampf(minf(ex, ey), 0.0, 1.0)
			fade = fade * fade * (3.0 - 2.0 * fade)
			mask[i] = fade
			# Store the ABSOLUTE relaxed surface height (metres above sea
			# level). The runtime blends to it by mask — no delta-vs-base
			# cancellation that smoothing or LOD filtering could break.
			delta[i] = h[i] * hrange + hmin
			flow[i] = clampf((log(1.0 + flow[i]) - lo) / maxf(hi - lo, 1e-4), 0.0, 1.0) * fade
			dep[i] = clampf(dep[i] / (dmax * 0.30), 0.0, 1.0) * fade
			ero[i] = clampf(ero[i] / (emax * 0.30), 0.0, 1.0) * fade
	# 3x3 blur passes on the delta: bilinear mesh sampling renders any
	# remaining single-texel wall as a needle pyramid; smoothing removes
	# that artifact class while the 2-3 texel valleys survive.
	for blur_pass in range(2):
		var dblur := PackedFloat32Array()
		dblur.resize(n * n)
		for y in range(1, n - 1):
			var row := y * n
			for x in range(1, n - 1):
				var i := row + x
				dblur[i] = (delta[i] * 4.0
					+ (delta[i - 1] + delta[i + 1] + delta[i - n] + delta[i + n]) * 2.0
					+ delta[i - n - 1] + delta[i - n + 1]
					+ delta[i + n - 1] + delta[i + n + 1]) / 16.0
		delta = dblur

	# Selective relaxation: any cell still stepping >4 m from its local
	# average gets pulled toward it, repeatedly. Steep texel walls converge;
	# already-smooth regions and channel floors are untouched.
	for sp in range(8):
		var sbuf := delta.duplicate()
		var changed := 0
		for y in range(1, n - 1):
			var row := y * n
			for x in range(1, n - 1):
				var i := row + x
				var avg := (delta[i - 1] + delta[i + 1]
					+ delta[i - n] + delta[i + n]) * 0.25
				if absf(delta[i] - avg) > 6.0:
					sbuf[i] = delta[i] + (avg - delta[i]) * 0.6
					changed += 1
		delta = sbuf
		if changed == 0:
			break
	patch.delta = delta

	# Extra-blurred mip for low-LOD chunks: their 9-37 m vertex spacing
	# would alias the 5.9 m texels into serrated mid-distance ridges.
	var coarse := delta.duplicate()
	for bp in range(4):
		var cblur := PackedFloat32Array()
		cblur.resize(n * n)
		for y in range(1, n - 1):
			var row := y * n
			for x in range(1, n - 1):
				var i := row + x
				cblur[i] = (coarse[i] * 4.0
					+ (coarse[i - 1] + coarse[i + 1] + coarse[i - n] + coarse[i + n]) * 2.0
					+ coarse[i - n - 1] + coarse[i - n + 1]
					+ coarse[i + n - 1] + coarse[i + n + 1]) / 16.0
		coarse = cblur
	patch.delta_coarse = coarse
	patch.flow = flow
	patch.deposit = dep
	patch.erosion = ero
	patch.mask = mask

	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://data"))
	var err := ResourceSaver.save(patch, out_path)
	var dmin_m := 1e9
	var dmax_m := -1e9
	var worst_step := 0.0
	for i in range(n * n):
		dmin_m = minf(dmin_m, delta[i])
		dmax_m = maxf(dmax_m, delta[i])
		if i % n != n - 1:
			worst_step = maxf(worst_step, absf(delta[i + 1] - delta[i]))
	print("[bake] saved %s (err=%d)  habs range %.1f .. %.1f m  worst texel step %.1f m" %
		[out_path, err, dmin_m, dmax_m, worst_step])
	quit(0)


static func _fill_rows(row0: int, count: int, n: int, extent_m: float,
		gen: TerrainGenerator, center: Vector3, t1: Vector3, t2: Vector3,
		holder: Array) -> void:
	var radius := gen.radius
	var rows := PackedFloat32Array()
	rows.resize(count * n)
	var lrows := PackedFloat32Array()
	lrows.resize(count * n)
	for y in range(count):
		var my := (float(row0 + y) / float(n - 1) - 0.5) * 2.0 * extent_m
		var row := y * n
		for x in range(n):
			var mx := (float(x) / float(n - 1) - 0.5) * 2.0 * extent_m
			var d := sqrt(mx * mx + my * my)
			var dir := center
			if d > 1e-6:
				var th := d / radius
				var u := (t1 * (mx / d) + t2 * (my / d))
				dir = (center * cos(th) + u * sin(th)).normalized()
			rows[row + x] = gen.height_at(dir)
			lrows[row + x] = gen.litho_zone(dir)
	holder.append(rows)
	holder.append(lrows)
