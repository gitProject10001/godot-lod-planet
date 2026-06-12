@tool
class_name TerrainGenerator
extends RefCounted
## Single source of truth for the planet's height field.
## Used by the chunk mesher (worker threads), analytic collision, projectile
## ground tests and spawn placement 窶・they all agree because they all call
## height_at(). Pure function of direction: thread-safe concurrent reads.
##
## Layers (all sampled on the unit sphere scaled to surface metres):
##  - continents: domain-warped fBm  -> landmass shapes, ocean basins
##  - mountains:  ridged fractal     -> ranges, only inland
##  - drainage:   two |fBm|~0 channel networks at different scales, carved
##                into the ranges -> dendritic erosion valleys and gullies,
##                the cheap-but-convincing stand-in for hydraulic erosion
##  - hills:      mid-frequency fBm  -> rolling detail everywhere
##  - rivers:     |fBm| ~ 0 channels -> carved below sea level so the ocean
##                sphere fills them (reads as rivers/fjords)
##  - lakes:      low-freq mask      -> inland depressions below sea level

var radius: float
var max_h: float
var floor_d: float

## Baked droplet-erosion layers (see tools/bake_erosion.gd). Loaded once,
## read-only afterwards -> safe to sample from mesher worker threads.
## Patches are placed non-overlapping; the first whose mask covers a
## direction wins. `patch` keeps the old single-patch API (slot 0).
const PATCH_PATHS := [ErosionPatch.RUNTIME_PATH, "res://data/erosion_patch2.res"]
var patches: Array = []
var patch: ErosionPatch:
	get:
		return null if patches.is_empty() else patches[0]

## The erosion baker turns this off so droplets simulate on the smooth macro
## surface; at runtime the metre-scale octaves are added on top of the bake.
var include_detail: bool = true

var _continent := FastNoiseLite.new()
var _mountain := FastNoiseLite.new()
var _hills := FastNoiseLite.new()
var _rivers := FastNoiseLite.new()
var _lakes := FastNoiseLite.new()
var _belts := FastNoiseLite.new()
var _drain_major := FastNoiseLite.new()
var _drain_minor := FastNoiseLite.new()
var _micro := FastNoiseLite.new()
var _rock := FastNoiseLite.new()
var _boulder := FastNoiseLite.new()
var _crag := FastNoiseLite.new()
var _litho := FastNoiseLite.new()


func _init(cfg: PlanetConfig, use_patch: bool = true) -> void:
	radius = cfg.radius
	max_h = cfg.max_mountain_height
	floor_d = cfg.ocean_floor_depth
	var s := cfg.terrain_seed
	# NOTE: no autoload references in this class 窶・it must compile in
	# --script mode (baker, diagnostics) where autoloads don't exist.
	if use_patch:
		for path in PATCH_PATHS:
			if ResourceLoader.exists(path):
				patches.append(ResourceLoader.load(path))

	# Domain warp MUST NOT fold: keep amplitude*frequency*2pi (times the
	# fractal octave sum!) well under 1, or the warped field develops
	# caustic creases at arbitrarily fine scales 窶・patchy bands of sharp
	# teeth all over mountain flanks. The terrain lab pinned the long-lived
	# "spikes" artifact to exactly this (stage 2). Single-octave warp only.
	_continent.seed = s
	_continent.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_continent.fractal_type = FastNoiseLite.FRACTAL_FBM
	_continent.fractal_octaves = 5
	_continent.frequency = 1.0 / 5200.0
	_continent.domain_warp_enabled = true
	_continent.domain_warp_type = FastNoiseLite.DOMAIN_WARP_SIMPLEX
	_continent.domain_warp_amplitude = 430.0   # product 0.77 窶・near the limit
	_continent.domain_warp_frequency = 1.0 / 3600.0
	_continent.domain_warp_fractal_type = FastNoiseLite.DOMAIN_WARP_FRACTAL_NONE

	# Post-fold-fix restoration: with the warp creases gone (the true spike
	# source), the ridged field can carry real crag again 窶・more octaves
	# and gain than the hunt-era "melt everything" settings.
	_mountain.seed = s + 101
	_mountain.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_mountain.fractal_type = FastNoiseLite.FRACTAL_RIDGED
	_mountain.fractal_octaves = 4
	_mountain.fractal_gain = 0.50
	_mountain.fractal_weighted_strength = 0.35
	_mountain.frequency = 1.0 / 1500.0

	# Orogenic belts: ranges form along elongated warped arcs (collision
	# zones), not as blobs scattered anywhere inland.
	_belts.seed = s + 111
	_belts.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_belts.fractal_type = FastNoiseLite.FRACTAL_RIDGED
	_belts.fractal_octaves = 2
	_belts.frequency = 1.0 / 4200.0
	_belts.domain_warp_enabled = true
	_belts.domain_warp_type = FastNoiseLite.DOMAIN_WARP_SIMPLEX
	_belts.domain_warp_amplitude = 300.0   # see fold warning above
	_belts.domain_warp_frequency = 1.0 / 5000.0
	_belts.domain_warp_fractal_type = FastNoiseLite.DOMAIN_WARP_FRACTAL_NONE

	_hills.seed = s + 202
	_hills.noise_type = FastNoiseLite.TYPE_SIMPLEX
	_hills.fractal_type = FastNoiseLite.FRACTAL_FBM
	_hills.fractal_octaves = 4
	_hills.frequency = 1.0 / 290.0

	_rivers.seed = s + 303
	_rivers.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_rivers.fractal_type = FastNoiseLite.FRACTAL_FBM
	_rivers.fractal_octaves = 2
	_rivers.frequency = 1.0 / 2600.0

	_lakes.seed = s + 404
	_lakes.noise_type = FastNoiseLite.TYPE_SIMPLEX
	_lakes.fractal_type = FastNoiseLite.FRACTAL_FBM
	_lakes.fractal_octaves = 2
	_lakes.frequency = 1.0 / 3300.0

	_drain_major.seed = s + 505
	_drain_major.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_drain_major.fractal_type = FastNoiseLite.FRACTAL_FBM
	_drain_major.fractal_octaves = 3
	_drain_major.frequency = 1.0 / 760.0

	_drain_minor.seed = s + 606
	_drain_minor.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_drain_minor.fractal_type = FastNoiseLite.FRACTAL_FBM
	_drain_minor.fractal_octaves = 3
	_drain_minor.frequency = 1.0 / 270.0

	_micro.seed = s + 707
	_micro.noise_type = FastNoiseLite.TYPE_SIMPLEX
	_micro.fractal_type = FastNoiseLite.FRACTAL_FBM
	_micro.fractal_octaves = 3
	_micro.frequency = 1.0 / 55.0

	# Metre-scale octaves: only resolved by the deepest LOD levels (the
	# quadtree meshes down to ~0.6 m spacing), giving rock- and house-sized
	# relief analytically 窶・no storage, infinite extent.
	_rock.seed = s + 808
	_rock.noise_type = FastNoiseLite.TYPE_SIMPLEX
	_rock.fractal_type = FastNoiseLite.FRACTAL_FBM   # ridged here makes
	_rock.fractal_octaves = 3                        # V-crease spike teeth
	_rock.frequency = 1.0 / 13.0

	_boulder.seed = s + 909
	_boulder.noise_type = FastNoiseLite.TYPE_SIMPLEX
	_boulder.fractal_type = FastNoiseLite.FRACTAL_FBM
	_boulder.fractal_octaves = 2
	_boulder.frequency = 1.0 / 4.2

	# Localized crag: sharp ridged pinnacle relief, gated by the lithology
	# mask below 窶・jagged bedrock ZONES (like a real arete or cliff band),
	# not crag everywhere.
	_crag.seed = s + 1010
	_crag.noise_type = FastNoiseLite.TYPE_SIMPLEX
	_crag.fractal_type = FastNoiseLite.FRACTAL_RIDGED
	_crag.fractal_octaves = 3
	_crag.fractal_gain = 0.45
	_crag.frequency = 1.0 / 48.0

	_litho.seed = s + 1111
	_litho.noise_type = FastNoiseLite.TYPE_SIMPLEX
	_litho.fractal_type = FastNoiseLite.FRACTAL_FBM
	_litho.fractal_octaves = 2
	_litho.frequency = 1.0 / 1100.0


## Height in metres relative to sea level for a unit direction (planet-local).
## `spacing` is the sampling interval in metres (mesh vertex spacing): layers
## whose wavelength the samples cannot represent fade out instead of
## aliasing into random per-vertex jitter 窶・unfiltered, mid-LOD chunks
## render serrated "spiky" ridges. 0.0 = full detail (collision, spawn...).
## `stage` cumulatively enables layers (terrain lab isolation): 1 base,
## 2 +mountain belts, 3 +drainage incision, 4 +rivers/lakes, 5 +detail
## octaves, 6 +baked erosion, 7 = 6 but forced coarse mip. 99 = everything.
func height_at(dir: Vector3, spacing: float = 0.0, stage: int = 99) -> float:
	var p := dir * radius
	var c := _continent.get_noise_3dv(p)            # ~[-1, 1], warped

	# Continental base: deep basins, shelf, coast, interior plateau.
	var land := smoothstep(-0.06, 0.30, c)
	var base := lerpf(-floor_d, 24.0, smoothstep(-0.72, 0.10, c)) \
		+ 150.0 * smoothstep(0.10, 0.95, c) \
		+ 28.0 * smoothstep(0.35, 0.62, c)

	# Orogenic belt mask: where ranges are allowed to rise. Foothill swell
	# lifts the ground around the belts so ranges grow out of uplands.
	var belt := 0.0
	var m := 0.0
	if stage >= 2:
		belt = smoothstep(0.42, 0.80, _belts.get_noise_3dv(p) * 0.5 + 0.5)
		base += belt * land * 55.0
		# Ridged mountains, gathered along the belts, away from coasts.
		# The smoothstep rounds the |x| fold at ridge crests (infinite
		# curvature otherwise -> knife-edge teeth on every ridgeline; the
		# terrain lab pinned the global spike artifact to exactly this).
		m = clampf(_mountain.get_noise_3dv(p) * 0.5 + 0.5, 0.0, 1.0)
		m = m * m * (3.0 - 2.0 * m)
		m = pow(m, 1.8) * (0.22 + 0.78 * belt)

	# Erosion approximation: carve dendritic drainage into the ranges.
	# Where the |noise| channel fields cross zero we get connected winding
	# valley networks; cutting them deeper into HIGH terrain mimics how water
	# incises mountains, and the squared falloff leaves sharp ridge crests
	# between catchments with smooth valley floors below.
	var valley := 0.0
	var gully := 0.0
	if stage >= 3:
		var dv := absf(_drain_major.get_noise_3dv(p))
		valley = 1.0 - smoothstep(0.0, 0.22, dv)
		valley *= valley
		var w_gully := 1.0 if spacing <= 0.1 \
			else clampf((100.0 / spacing - 2.0) / 2.0, 0.0, 1.0)
		if w_gully > 0.0:
			var dg := absf(_drain_minor.get_noise_3dv(p))
			# Wide-ish shallow ravines (deep NARROW slots comb ridgelines).
			gully = 1.0 - smoothstep(0.0, 0.18, dg)
			gully *= gully * w_gully
	var incision := clampf(valley * 0.70 + gully * 0.18, 0.0, 0.72)
	var m_eroded := m * (1.0 - incision * (0.22 + 0.36 * m))
	var mountain_h := m_eroded * max_h * smoothstep(0.06, 0.50, c)

	# Rolling hills, damped over open ocean, inside valley floors (sediment
	# fill) AND on mountain mass 窶・+-26 m bumps riding a steep flank render
	# as radial teeth, so big ranges get smooth flanks instead.
	var hill_h := _hills.get_noise_3dv(p) * 26.0 * (0.35 + 0.65 * land) \
		* (1.0 - valley * 0.55) * (1.0 - m * 0.75)

	# River channels: where the low-octave field crosses zero, carve a thin
	# winding canyon just below sea level so water fills it.
	var carve := 0.0
	var sink := 0.0
	if stage >= 4:
		var rv := absf(_rivers.get_noise_3dv(p))
		var ch := 1.0 - smoothstep(0.0, 0.065, rv)
		ch = ch * ch * (3.0 - 2.0 * ch)
		# Rivers flow AROUND mountain cores, not across summits 窶・without
		# this mask they slice high massifs into vertical-walled mesa
		# towers (the lab's stage-4 "blocks").
		carve = ch * (16.0 + maxf(base, 0.0) * 1.15 + mountain_h * 0.30) \
			* smoothstep(0.02, 0.20, c) * (1.0 - smoothstep(0.30, 0.70, m))
		# Lake basins: occasional flat inland depressions below sea level.
		var lk := _lakes.get_noise_3dv(p)
		var basin := smoothstep(0.52, 0.72, lk) * smoothstep(0.55, 0.20, m) \
			* smoothstep(0.08, 0.30, c)
		sink = basin * (maxf(base + hill_h, 0.0) + 10.0) * 1.15

	var h := base + mountain_h + hill_h - carve - sink
	h = clampf(h, -floor_d, max_h + 60.0)

	# Baked erosion: blend straight to the ABSOLUTE relaxed surface height.
	# (Storing a delta and re-adding it over the runtime macro relies on
	# perfect cancellation, which blur/LOD filtering break differently per
	# LOD 窶・that mismatch was a stubborn source of high-LOD spike fields.)
	var e_flow := 0.0
	if stage >= 6:
		for p2 in patches:
			var pt: ErosionPatch = p2
			# Coarse mip when the mesh can't resolve the bake texels
			# (threshold derived per patch: any --grid size stays clean).
			var texel := pt.extent_m * 2.0 / float(pt.grid_n)
			var coarse := spacing > texel * 1.02 or stage == 7
			var s3 := pt.sample_habs_flow_mask(dir, radius, coarse)
			if s3.z > 0.001:
				h = lerpf(h, s3.x, s3.z)
				e_flow = s3.y
				break

	if include_detail and stage >= 5:
		var fdamp := 1.0 - e_flow * 0.85
		# Detail amplitude peaks on MID slopes, with a moderate crag
		# allowance back on the high peaks now the fold bug is gone.
		var m_mid := clampf(m * (1.0 - m) * 4.0, 0.0, 1.0) \
			+ 0.35 * smoothstep(0.55, 0.95, m)
		# Per-layer Nyquist fade: a layer only contributes when the sample
		# spacing resolves its wavelength (also skips its noise call).
		var w_mi := 1.0
		var w_ro := 1.0
		var w_bo := 1.0
		if spacing > 0.1:
			w_mi = clampf((55.0 / spacing - 2.0) / 2.0, 0.0, 1.0)
			w_ro = clampf((13.0 / spacing - 2.0) / 2.0, 0.0, 1.0)
			w_bo = clampf((4.2 / spacing - 2.0) / 2.0, 0.0, 1.0)
		# Metre-scale roughness. Amplitudes MUST stay small: bumps displace
		# radially, so on steep walls big bumps render as upward teeth.
		if w_mi > 0.0:
			h += _micro.get_noise_3dv(p) * (0.8 + 2.2 * m_mid) * land * fdamp * w_mi
		if w_ro > 0.0:
			h += _rock.get_noise_3dv(p) * (0.5 + 1.3 * m_mid) * land * fdamp * w_ro
		if w_bo > 0.0:
			h += _boulder.get_noise_3dv(p) * (0.3 + 0.7 * m_mid) * land * fdamp * w_bo
		# Crag zones: where the lithology field says "exposed bedrock" AND
		# the ground is mountainous, add real pinnacle-scale ridged relief.
		# Elsewhere this contributes nothing 窶・grassy ridges stay walkable.
		var w_cr := 1.0 if spacing <= 0.1 \
			else clampf((48.0 / spacing - 2.0) / 2.0, 0.0, 1.0)
		if w_cr > 0.0:
			var zone := smoothstep(0.55, 0.80, _litho.get_noise_3dv(p) * 0.5 + 0.5) \
				* smoothstep(0.30, 0.65, m)
			if zone > 0.02:
				var cr := _crag.get_noise_3dv(p) * 0.5 + 0.5
				h += cr * 16.0 * zone * land * fdamp * w_cr

	# Real incision along the strongest waterlines; trunk rivers get
	# proportionally deeper, wider beds.
	h -= e_flow * e_flow * 9.0 * (1.0 + e_flow)
	# Last line of defence: a single non-finite or absurd height reaching a
	# chunk mesh explodes it into a radial spike ball.
	if not is_finite(h) or absf(h) > 1500.0:
		return 0.0
	return h


## Exposed-bedrock factor 0..1 (lithology field; same mask that gates the
## crag layer). The erosion baker uses it for two-material thermal erosion:
## hard rock holds cliff angles, soft ground slumps into scree fans.
func litho_zone(dir: Vector3) -> float:
	return smoothstep(0.55, 0.80, _litho.get_noise_3dv(dir * radius) * 0.5 + 0.5)


## Terrain surface radius (>= sea level it's rock, < sea level water covers it).
func surface_radius(dir: Vector3) -> float:
	return radius + height_at(dir)


## Deterministic scan for a coastal spawn with mountains nearby. Shared by
## the game (main.gd) and the erosion baker so both agree on the site.
func find_spawn_site() -> Vector3:
	var best := Vector3.UP
	var best_score := -1e9
	var n := 700
	for k in range(n):
		var t := float(k) / float(n)
		var inc := acos(1.0 - 2.0 * t)
		var az := TAU * 0.61803398875 * float(k)
		var dir := Vector3(sin(inc) * cos(az), cos(inc), sin(inc) * sin(az))
		var h := height_at(dir)
		if h < 8.0 or h > 90.0 or absf(dir.y) > 0.7:
			continue
		var arc := 1600.0 / radius
		var t1 := dir.cross(Vector3.UP).normalized()
		var t2 := dir.cross(t1).normalized()
		var has_sea := false
		var peak := 0.0
		for a in range(8):
			var ang := TAU * float(a) / 8.0
			var nd := (dir + (t1 * cos(ang) + t2 * sin(ang)) * arc).normalized()
			var nh := height_at(nd)
			if nh < -5.0:
				has_sea = true
			peak = maxf(peak, nh)
		var score := (100.0 if has_sea else 0.0) + peak * 0.5 - absf(h - 40.0)
		if score > best_score:
			best_score = score
			best = dir
	return best


## Approximate outward surface normal at a direction, planet-local.
func surface_normal(dir: Vector3, eps: float = 2.0) -> Vector3:
	var t := dir.cross(Vector3.UP)
	if t.length_squared() < 1e-6:
		t = dir.cross(Vector3.RIGHT)
	t = t.normalized()
	var b := dir.cross(t).normalized()
	var e := eps / radius
	var p0 := (dir + t * e).normalized()
	var p1 := (dir - t * e).normalized()
	var p2 := (dir + b * e).normalized()
	var p3 := (dir - b * e).normalized()
	var dt := (p0 * surface_radius(p0) - p1 * surface_radius(p1))
	var db := (p2 * surface_radius(p2) - p3 * surface_radius(p3))
	var n := db.cross(dt).normalized()
	if n.dot(dir) < 0.0:
		n = -n
	return n
