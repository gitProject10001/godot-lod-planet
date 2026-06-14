extends SceneTree
## Offline impact-cratering bake (run once, commit the .res):
##   godot --headless --path . --script tools/bake_craters.gd -- --count=7000 --shot
##
## NOT an SPH/hydrocode shock simulation — that is research-grade and models
## physics whose visible OUTCOME is well-known crater morphology. This bakes the
## outcome directly, which is how cratered worlds are actually synthesised:
##
##  1. Draw a crater population from a realistic size-frequency distribution
##     (cumulative N(>D) ~ D^-2: many small, few huge), at random points.
##  2. Stamp them OLDEST -> YOUNGEST. Each impact:
##       - excavates a bowl (depth ~ 0.2 D simple; flatter + central peak +
##         terraces for large "complex" craters),
##       - raises a rim (~ 0.045 D) above the pre-impact surface,
##       - lays a volume-decaying ejecta blanket (~ r^-3) with faint rays.
##     The interior REPLACES the prior surface (young craters erase old ones)
##     and the ejecta BURIES the surroundings — together that is superposition,
##     the thing that makes a real cratered surface read as layered history.
##  3. A light "gardening" blur softens everything (regolith), then a blurred
##     mip is stored for low-LOD anti-aliasing.
##
## Output: a global equirectangular CraterField -> res://data/crater_field.res,
## sampled in TerrainGenerator.height_at(). --shot writes an equatorial hillshade
## to dev_shots/crater_bake.png for eyeball verification.

var width := 2048                  # equator texels (height = width/2)
var count := 7000                  # craters in the resolved size range
var d_min := 24.0                  # smallest baked crater diameter, m
var d_max := 620.0                 # largest "ordinary" crater, m
var basins := 9                    # extra large impact basins (d_max .. basin_max)
var basin_max := 1150.0
var d_complex := 190.0             # simple -> complex morphology transition, m
var want_shot := false
var out_path := CraterField.RUNTIME_PATH

var radius := 0.0
var seed_v := 0
var W := 0
var H := 0
var field := PackedFloat32Array()


func _init() -> void:
	var moon := PlanetConfig.make_moon()
	radius = moon.radius
	seed_v = moon.terrain_seed
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--count="):
			count = int(arg.get_slice("=", 1))
		elif arg.begins_with("--width="):
			width = int(arg.get_slice("=", 1))
		elif arg.begins_with("--radius="):
			radius = float(arg.get_slice("=", 1))
		elif arg.begins_with("--seed="):
			seed_v = int(arg.get_slice("=", 1))
		elif arg.begins_with("--out="):
			out_path = arg.get_slice("=", 1)
		elif arg == "--shot":
			want_shot = true

	W = width
	H = width / 2
	field.resize(W * H)           # zero-initialised
	var texel := TAU * radius / float(W)
	print("[crater] radius %.0fm  grid %dx%d  texel ~%.1fm  craters %d (+%d basins)" %
		[radius, W, H, texel, count, basins])

	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v

	var t0 := Time.get_ticks_msec()
	# Big basins first (oldest), then the power-law population youngest-last so
	# small fresh craters pepper the big old floors.
	for b in range(basins):
		_stamp(rng.randf_range(d_max, basin_max), _rand_dir(rng), rng)
	for k in range(count):
		_stamp(_sample_diameter(rng), _rand_dir(rng), rng)
	print("[crater] stamped in %.1fs" % ((Time.get_ticks_msec() - t0) / 1000.0))

	# Regolith gardening: one light blur softens rims/ejecta a touch.
	field = _blur(field, 1)
	var coarse := _blur(field, 3)   # low-LOD mip

	var cf := CraterField.new()
	cf.width = W
	cf.height = H
	cf.radius = radius
	cf.field = field
	cf.field_coarse = coarse

	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://data"))
	var err := ResourceSaver.save(cf, out_path)
	var lo := 1e9
	var hi := -1e9
	for v in field:
		lo = minf(lo, v)
		hi = maxf(hi, v)
	print("[crater] saved %s (err=%d)  displacement %.1f .. %.1f m" % [out_path, err, lo, hi])

	if want_shot:
		_hillshade()
	quit(0)


## Inverse-CDF sample of a cumulative power law  N(>D) ∝ D^-2  on [d_min,d_max].
func _sample_diameter(rng: RandomNumberGenerator) -> float:
	var a := pow(d_min, -2.0)
	var b := pow(d_max, -2.0)
	var u := rng.randf()
	return pow(u * (a - b) + b, -0.5)


func _rand_dir(rng: RandomNumberGenerator) -> Vector3:
	var y := rng.randf() * 2.0 - 1.0           # uniform on sphere
	var r := sqrt(maxf(0.0, 1.0 - y * y))
	var ph := rng.randf() * TAU
	return Vector3(r * cos(ph), y, r * sin(ph))


## Stamp one crater (centre dir c, diameter D) onto the equirect field.
func _stamp(d: float, c: Vector3, rng: RandomNumberGenerator) -> void:
	var rad := d * 0.5                          # crater radius, m
	var complex := d > d_complex
	var depth := d * (0.13 if complex else 0.20)
	var rim_h := d * 0.045
	var r_ej := rad * 2.3                       # ejecta reach, m
	var ej0 := rim_h * 0.85
	var peak_h := (d * 0.10) if complex else 0.0
	var th_out := r_ej / radius                 # angular outer radius
	var cos_out := cos(th_out)

	# Tangent frame at the impact for ejecta-ray azimuth.
	var tang := c.cross(Vector3.UP)
	if tang.length_squared() < 1e-6:
		tang = c.cross(Vector3.RIGHT)
	tang = tang.normalized()
	var bita := c.cross(tang)
	var ray_k := float(6 + (rng.randi() % 7))
	var ray_ph := rng.randf() * TAU

	# Pre-impact reference height (sampled once, so the interior overprints
	# whatever was there before).
	var g := CraterField.dir_to_texel(c, W, H)
	var cx := int(round(g.x))
	var cy := clampi(int(round(g.y)), 0, H - 1)
	var ref := _at(cx, cy)

	# lon/lat texel bounding box (lon span widens away from the equator).
	var lat_c := asin(clampf(c.y, -1.0, 1.0))
	var dlat := int(ceil(th_out / PI * float(H))) + 1
	var coslat := maxf(cos(lat_c), 1e-3)
	var dlon := mini(int(ceil(th_out / (TAU * coslat) * float(W))) + 1, W / 2)

	for yy in range(cy - dlat, cy + dlat + 1):
		if yy < 0 or yy >= H:
			continue
		var row := yy * W
		for xx in range(cx - dlon, cx + dlon + 1):
			var xw := ((xx % W) + W) % W
			var dt := CraterField.texel_dir(xw, yy, W, H)
			var ca := dt.dot(c)
			if ca < cos_out:
				continue
			var r := acos(clampf(ca, -1.0, 1.0)) * radius
			var rr := r / rad                   # 0 centre, 1 rim
			var idx := row + xw

			# Interior: replace toward the bowl/peak profile (overprint).
			if rr < 1.0:
				var bowl: float
				if complex:
					var ff := 0.55                # flat-floor fraction
					if rr < ff:
						bowl = -depth
					else:
						var tt := (rr - ff) / (1.0 - ff)
						bowl = -depth * (1.0 - tt * tt)
					if rr < 0.30:                 # central peak
						var pk := 1.0 - rr / 0.30
						bowl += peak_h * pk * pk
					bowl += 0.04 * d * sin(rr * 9.0) * smoothstep(1.0, 0.5, rr)  # terraces
				else:
					bowl = -depth * (1.0 - rr * rr)
				var target := ref + bowl
				var w_in := smoothstep(1.0, 0.82, rr)
				field[idx] = lerpf(field[idx], target, w_in)

			# Raised rim ring centred on r = rad.
			var rim := rim_h * exp(-pow((rr - 1.0) / 0.22, 2.0))

			# Ejecta blanket (r^-3, zero at the outer edge) with faint rays.
			var ejecta := 0.0
			if rr > 1.0:
				var e := pow(1.0 / rr, 3.0) - pow(rad / r_ej, 3.0)
				if e > 0.0:
					var az := atan2(dt.dot(bita), dt.dot(tang))
					var ray := 0.7 + 0.3 * pow(0.5 + 0.5 * sin(az * ray_k + ray_ph), 2.0)
					ejecta = e * ej0 * ray
			field[idx] += rim + ejecta


func _at(x: int, y: int) -> float:
	return field[clampi(y, 0, H - 1) * W + (((x % W) + W) % W)]


## Separable-ish box blur with longitude wrap and latitude clamp, n passes.
func _blur(src: PackedFloat32Array, passes: int) -> PackedFloat32Array:
	var a := src
	for _p in range(passes):
		var b := PackedFloat32Array()
		b.resize(W * H)
		# horizontal (wrap)
		for y in range(H):
			var row := y * W
			for x in range(W):
				var xm := (x - 1 + W) % W
				var xp := (x + 1) % W
				b[row + x] = (a[row + xm] + a[row + x] * 2.0 + a[row + xp]) * 0.25
		# vertical (clamp)
		var cfld := PackedFloat32Array()
		cfld.resize(W * H)
		for y in range(H):
			var row := y * W
			var rym := maxi(y - 1, 0) * W
			var ryp := mini(y + 1, H - 1) * W
			for x in range(W):
				cfld[row + x] = (b[rym + x] + b[row + x] * 2.0 + b[ryp + x]) * 0.25
		a = cfld
	return a


## Equatorial hillshade PNG (middle latitudes only, where equirect is least
## distorted) so crater morphology can be checked without flying to the moon.
func _hillshade() -> void:
	var y0 := int(H * 0.30)
	var y1 := int(H * 0.70)
	var sh := y1 - y0
	var img := Image.create(W, sh, false, Image.FORMAT_RGB8)
	var light := Vector3(-0.5, 0.5, 0.7).normalized()
	var dy_m := PI * radius / float(H)
	for y in range(y0, y1):
		var lat := (float(y) + 0.5) / float(H) * PI - PI * 0.5
		var dx_m := maxf(TAU * radius * cos(lat) / float(W), 1.0)
		var row := y * W
		for x in range(W):
			var xm := (x - 1 + W) % W
			var xp := (x + 1) % W
			var dzdx := (field[row + xp] - field[row + xm]) / (2.0 * dx_m)
			var dzdy := (_at(x, y + 1) - _at(x, y - 1)) / (2.0 * dy_m)
			var n := Vector3(-dzdx, -dzdy, 1.0).normalized()
			var s := clampf(n.dot(light), 0.0, 1.0)
			s = 0.15 + 0.85 * s
			img.set_pixel(x, y - y0, Color(s, s, s))
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://dev_shots"))
	img.save_png("res://dev_shots/crater_bake.png")
	print("[crater] hillshade -> dev_shots/crater_bake.png")
