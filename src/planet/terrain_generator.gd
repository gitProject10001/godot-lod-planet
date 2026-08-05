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
var tectonic: bool = true        # mountain belts / ranges / rivers (off for moons)
var relief_scale: float = 1.0    # scales regional undulation (small for moons)
var crater_strength: float = 0.0
# Baked impact craters (tools/bake_craters.gd). When present this realistic
# global field replaces the analytic cellular fallback below.
var crater_field: CraterField = null
# Analytic fallback craters (no bake present): F1 distance + cell value / octave.
var _crater_bd: FastNoiseLite
var _crater_bv: FastNoiseLite
var _crater_sd: FastNoiseLite
var _crater_sv: FastNoiseLite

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

# Noise layers — assigned from cfg.noise (a TerrainNoiseSet resource) if set,
# else from TerrainNoiseSet.make_default(seed). See terrain_noise_set.gd.
var _continent: FastNoiseLite
var _mountain: FastNoiseLite
var _hills: FastNoiseLite
var _rivers: FastNoiseLite
var _lakes: FastNoiseLite
var _belts: FastNoiseLite
var _drain_major: FastNoiseLite
var _drain_minor: FastNoiseLite
var _micro: FastNoiseLite
var _rock: FastNoiseLite
var _boulder: FastNoiseLite
var _crag: FastNoiseLite
var _litho: FastNoiseLite
var _scatter_cluster: FastNoiseLite   # low-freq "rocky field" patches for scatter


func _init(cfg: PlanetConfig, use_patch: bool = true) -> void:
	radius = cfg.radius
	max_h = cfg.max_mountain_height
	floor_d = cfg.ocean_floor_depth
	tectonic = cfg.tectonic
	relief_scale = cfg.relief_scale
	var s := cfg.terrain_seed
	# NOTE: no autoload references in this class 窶・it must compile in
	# --script mode (baker, diagnostics) where autoloads don't exist.
	# Erosion patches belong to the lush planet; a rocky moon ignores them.
	if use_patch and not cfg.rocky_world:
		for path in PATCH_PATHS:
			if ResourceLoader.exists(path):
				patches.append(ResourceLoader.load(path))

	# Noise comes from the assigned TerrainNoiseSet (editable .tres) or the
	# proven defaults. All tuning + danger notes live in
	# terrain_noise_set.gd::make_default.
	var ns: TerrainNoiseSet = cfg.noise if cfg.noise != null else TerrainNoiseSet.make_default(s)
	_continent = ns.continent
	_mountain = ns.mountain
	_belts = ns.belts
	_hills = ns.hills
	_rivers = ns.rivers
	_lakes = ns.lakes
	_drain_major = ns.drain_major
	_drain_minor = ns.drain_minor
	_micro = ns.micro
	_rock = ns.rock
	_boulder = ns.boulder
	_crag = ns.crag
	_litho = ns.litho

	crater_strength = cfg.crater_strength
	if crater_strength > 0.0:
		# Per-body field: a config can point at its own baked displacement
		# (moon2 = height-map image bake); empty -> the shared crater bake.
		var fpath := cfg.crater_field_path
		if fpath.is_empty():
			fpath = CraterField.RUNTIME_PATH
		if ResourceLoader.exists(fpath):
			crater_field = ResourceLoader.load(fpath)
		else:
			# No bake -> the old analytic cellular craters keep the moon usable.
			_crater_bd = _make_cellular(s + 1300, 1.0 / 850.0, FastNoiseLite.RETURN_DISTANCE)
			_crater_bv = _make_cellular(s + 1300, 1.0 / 850.0, FastNoiseLite.RETURN_CELL_VALUE)
			_crater_sd = _make_cellular(s + 1301, 1.0 / 240.0, FastNoiseLite.RETURN_DISTANCE)
			_crater_sv = _make_cellular(s + 1301, 1.0 / 240.0, FastNoiseLite.RETURN_CELL_VALUE)

	# Low-frequency patch mask so surface scatter clumps into rocky fields /
	# meadows instead of carpeting evenly (used by debris_field below).
	_scatter_cluster = FastNoiseLite.new()
	_scatter_cluster.seed = s + 1717
	_scatter_cluster.noise_type = FastNoiseLite.TYPE_SIMPLEX
	_scatter_cluster.fractal_type = FastNoiseLite.FRACTAL_FBM
	_scatter_cluster.fractal_octaves = 3
	_scatter_cluster.frequency = 1.0 / 700.0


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
	if tectonic and stage >= 2:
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
	if tectonic and stage >= 3:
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
	if tectonic and stage >= 4:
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

	# Regional relief (continental swell + hills) scales down on small bodies so
	# the surface reads round; tectonic terms (mountains/rivers) are already 0
	# when tectonic is off. Craters are added at full depth afterwards.
	var h := base * relief_scale + mountain_h + hill_h * relief_scale - carve - sink
	var lo := -floor_d
	if crater_strength > 0.0:
		lo -= 280.0          # let impact bowls cut below the reference sphere
		if crater_field != null:
			# Baked field: bilinear, with the blurred mip when the mesh is too
			# coarse to resolve the bake texels (anti-aliasing, like erosion).
			var ctexel := TAU * crater_field.radius / float(crater_field.width)
			h += crater_field.sample(dir, spacing > ctexel * 1.3) * crater_strength
		else:
			h += _craters(p)
	h = clampf(h, lo, max_h + 160.0)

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


## Surface-scatter accumulation signals (pure noise reads -> thread-safe for the
## scatter workers). ScatterBuilder weights these per kind so debris concentrates
## where it really collects instead of carpeting the surface evenly:
##   x = gully proximity (1 on drainage lines, where loose rock washes & gathers)
##   y = cluster value    (RAW low-freq patch field ~[-1,1]; +ve = rocky-field
##                         patches, -ve = grassy-meadow patches → the two
##                         anti-correlate so they fall in different places)
##   z = lithology         (exposed bedrock that sheds rock, 0..1)
func debris_field(dir: Vector3) -> Vector3:
	var p := dir * radius
	var gully := 1.0 - smoothstep(0.0, 0.16, absf(_drain_minor.get_noise_3dv(p)))
	var cluster := _scatter_cluster.get_noise_3dv(p)
	return Vector3(gully, cluster, litho_zone(dir))


## Terrain surface radius (>= sea level it's rock, < sea level water covers it).
func surface_radius(dir: Vector3) -> float:
	return radius + height_at(dir)


static func _make_cellular(seed_v: int, freq: float, ret: int) -> FastNoiseLite:
	var n := FastNoiseLite.new()
	n.seed = seed_v
	n.noise_type = FastNoiseLite.TYPE_CELLULAR
	n.frequency = freq
	n.cellular_distance_function = FastNoiseLite.DISTANCE_EUCLIDEAN
	n.cellular_return_type = ret
	n.cellular_jitter = 0.9
	return n


## Impact-crater field: bowl-shaped depressions with raised rims, two sizes.
## d = F1 distance to the cell's crater centre (~0 at centre); v gates which
## cells are cratered and scales their size.
func _craters(p: Vector3) -> float:
	return (_crater_octave(_crater_bd, _crater_bv, p, 150.0, 40.0, 0.45)
		+ _crater_octave(_crater_sd, _crater_sv, p, 36.0, 10.0, 0.50)) * crater_strength


func _crater_octave(dn: FastNoiseLite, vn: FastNoiseLite, p: Vector3,
		depth: float, rim: float, gate: float) -> float:
	var v := vn.get_noise_3dv(p) * 0.5 + 0.5
	if v < gate:
		return 0.0
	var d: float = clampf(dn.get_noise_3dv(p) * 0.5 + 0.5, 0.0, 1.0)
	var scale := 0.55 + 0.45 * v
	# Bowl: deep at the centre, flattening out by d~0.45. Rim: a raised
	# gaussian ring just outside the bowl. Both fade past the crater.
	var bowl := -depth * scale * (1.0 - smoothstep(0.0, 0.42, d))
	var ring := rim * scale * exp(-pow((d - 0.50) / 0.15, 2.0))
	return bowl + ring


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
