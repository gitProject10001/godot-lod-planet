extends SceneTree
## Bake MOON2's surface from a HEIGHT-MAP IMAGE (run once, commit the .res):
##   godot --headless --path . --script tools/bake_moon2_field.gd -- --shot
##
## Source: assets/moon2_height.png — a 2:1 equirectangular grayscale height map
## (bright = high, dark = low). Baked into the same CraterField equirect
## displacement format the first moon's crater bake uses, so the generator
## samples it by direction with zero new runtime code (cfg.crater_field_path).
##
## The map is deliberately ALTERED a little so the body isn't a 1:1 copy:
##  - gentle DOMAIN WARP (noise shifts the sample point ~3 texels) so basin
##    edges and crater rims wander off the source,
##  - amplitude modulation (±12%) so regions rise/sink differently,
##  - two additive noise octaves (±10 m regional, ±3 m local).
## A blurred coarse mip is stored for low-LOD anti-aliasing (like the crater
## bake). Metre-scale close-up grain comes from the generator's detail octaves.
##
## RE-BAKE if the image, amplitude or alteration seeds change.

const SRC := "res://assets/moon2_height.png"
const OUT := "res://data/moon2_field.res"
const MARE_OUT := "res://data/moon2_mare.res"

## Full black->white span in metres.
##
## REALISTIC BASELINE = 21 m, by construction: the source is a real lunar map
## whose texel is ~10.6 km on the real Moon but only ~11 m on this 1800 m sphere
## — horizontal is compressed ~965x (1737.4 km / 1.8 km). Scaling the vertical by
## that SAME factor reproduces real lunar SLOPES exactly: the Moon's ~19.9 km
## relief span / 965 = ~21 m (~0.58% of radius, vs the real Moon's ~0.57%).
##
## This is the LOW-FREQUENCY (basin / mare) scale. Kept near realistic because
## it drives the SILHOUETTE — inflating it is what makes a moon read as a lumpy
## potato. Crater depth is boosted separately by `detail_gain` below.
## Scale `PlanetConfig.regolith_height_tone` with this (≈ amp / 2).
var amp := 23.0

## Crater accentuation. The map is split into two bands with a heavy blur:
## LOW = basins/maria (silhouette), HIGH = crater rims, bowls and ridges. Only
## the HIGH band is multiplied by this, so craters gain real depth and grazing
## shadows while the body's outline stays near-circular. Raising `amp` instead
## would inflate the basins too and bring the potato silhouette back.
var detail_gain := 4.0
var detail_cut := 24            # blur passes defining the low band (~4 texels)
var want_shot := false

var _w := 0
var _h := 0
var _lum := PackedFloat32Array()


func _init() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--amp="):
			amp = float(arg.get_slice("=", 1))
		elif arg.begins_with("--detail="):
			detail_gain = float(arg.get_slice("=", 1))
		elif arg == "--shot":
			want_shot = true

	var cfg := PlanetConfig.make_moon2()
	var img := Image.load_from_file(ProjectSettings.globalize_path(SRC))
	if img == null:
		push_error("[moon2] cannot load " + SRC)
		quit(1)
		return
	_w = img.get_width()
	_h = img.get_height()
	_lum.resize(_w * _h)
	for y in range(_h):
		for x in range(_w):
			_lum[y * _w + x] = img.get_pixel(x, y).r
	var texel := TAU * cfg.radius / float(_w)
	print("[moon2] src %dx%d  radius %.0fm  texel ~%.1fm  amp ±%.0fm" %
		[_w, _h, cfg.radius, texel, amp * 0.5])

	# Alteration noises (fixed seeds -> reproducible bake).
	var wx := _noise(cfg.terrain_seed + 11, 0.0021)   # domain-warp x (texels)
	var wy := _noise(cfg.terrain_seed + 12, 0.0021)   # domain-warp y
	var am := _noise(cfg.terrain_seed + 13, 0.0013)   # amplitude modulation
	var a1 := _noise(cfg.terrain_seed + 14, 0.0014)   # additive regional
	var a2 := _noise(cfg.terrain_seed + 15, 0.0056)   # additive local

	var field := PackedFloat32Array()
	field.resize(_w * _h)
	var t0 := Time.get_ticks_msec()
	for y in range(_h):
		for x in range(_w):
			var dir := CraterField.texel_dir(x, y, _w, _h)
			var p := dir * cfg.radius
			# Warped source read: shift the sample point a few texels.
			var l := _bilerp(float(x) + wx.get_noise_3dv(p) * 3.0,
				float(y) + wy.get_noise_3dv(p) * 3.0)
			var mod := 1.0 + am.get_noise_3dv(p) * 0.12
			# Additive alteration is a FRACTION of amp, so it stays subordinate
			# to the map at any amplitude (absolute metres would swamp a
			# realistically-scaled field).
			field[y * _w + x] = (l - 0.5) * amp * mod \
				+ a1.get_noise_3dv(p) * amp * 0.038 + a2.get_noise_3dv(p) * amp * 0.011
	print("[moon2] field baked in %.1fs" % [(Time.get_ticks_msec() - t0) / 1000.0])

	var lo := field[0]
	var hi := field[0]
	for v in field:
		lo = minf(lo, v)
		hi = maxf(hi, v)
	print("[moon2] displacement range %.1f .. %.1f m" % [lo, hi])

	# Two-band split: accentuate CRATERS without inflating the silhouette.
	# `low` (heavy blur) is the basin/mare shape that sets the outline; the
	# residual is crater rims/bowls/ridges. Boosting only the residual deepens
	# craters and lengthens their grazing shadows while the body stays round.
	var t1 := Time.get_ticks_msec()
	var low := _blurred(field, detail_cut)
	for i in range(field.size()):
		field[i] = low[i] + (field[i] - low[i]) * detail_gain
	var blo := low[0]
	var bhi := low[0]
	for v in low:
		blo = minf(blo, v)
		bhi = maxf(bhi, v)
	print("[moon2] detail boost x%.1f (low band %d passes) in %.1fs; basins %.1f..%.1f m"
		% [detail_gain, detail_cut, (Time.get_ticks_msec() - t1) / 1000.0, blo, bhi])

	# MARE MAP: the low band, normalised, saved as an equirect texture the
	# terrain shader samples BY DIRECTION for regolith tone. Needed because once
	# craters are boosted, total vertex height is dominated by crater relief and
	# no longer says "basin vs highland" — so maria can't be derived from height.
	# CONTRAST STRETCH, not a min/max normalise: heavy blurring bunches the low
	# band around its mean, so scaling by the (outlier-driven) full range leaves
	# everything near 0.5 = flat mid-grey with no visible maria. Spread it about
	# the mean in units of its own standard deviation instead.
	var mean := 0.0
	for v in low:
		mean += v
	mean /= float(low.size())
	var var_sum := 0.0
	for v in low:
		var_sum += (v - mean) * (v - mean)
	var sd := sqrt(var_sum / float(low.size()))
	print("[moon2] mare band mean %.1f m, sd %.1f m" % [mean, sd])
	var mimg := Image.create(_w, _h, false, Image.FORMAT_R8)
	var k := maxf(sd * 2.2, 0.001)          # +-2.2 sd spans the tone ramp
	for y in range(_h):
		for x in range(_w):
			var t := clampf((low[y * _w + x] - mean) / k * 0.5 + 0.5, 0.0, 1.0)
			mimg.set_pixel(x, y, Color(t, t, t))
	var merr := ResourceSaver.save(ImageTexture.create_from_image(mimg), MARE_OUT)
	print("[moon2] saved %s (err %d)" % [MARE_OUT, merr])
	if want_shot:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://dev_shots"))
		mimg.save_png(ProjectSettings.globalize_path("res://dev_shots/moon2_mare.png"))
		print("[moon2] mare map -> dev_shots/moon2_mare.png")

	# "Gardening" blur (like the crater bake): kills 1-texel needles the boost
	# would otherwise sharpen. Raised to 3 passes (~15 m low-pass) to round crater
	# rims and soften the surface — craters span several texels so they keep their
	# shape, they just stop reading as hard-edged pits.
	field = _blurred(field, 3)
	var lo2 := field[0]
	var hi2 := field[0]
	for v in field:
		lo2 = minf(lo2, v)
		hi2 = maxf(hi2, v)
	print("[moon2] after gardening blur: %.1f .. %.1f m" % [lo2, hi2])

	var cf := CraterField.new()
	cf.width = _w
	cf.height = _h
	cf.radius = cfg.radius
	cf.field = field
	cf.field_coarse = _blurred(field, 4)
	var err := ResourceSaver.save(cf, OUT)
	print("[moon2] saved %s (err %d)" % [OUT, err])

	if want_shot:
		_hillshade(field, texel)
	quit(0)


func _noise(seed_v: int, freq: float) -> FastNoiseLite:
	var n := FastNoiseLite.new()
	n.seed = seed_v
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.frequency = freq
	n.fractal_octaves = 2
	return n


## Bilinear read of the source luminance; x wraps (longitude), y clamps (poles).
func _bilerp(gx: float, gy: float) -> float:
	var x0 := floori(gx)
	var y0 := clampi(floori(gy), 0, _h - 1)
	var y1 := clampi(y0 + 1, 0, _h - 1)
	var fx := gx - float(x0)
	var fy := clampf(gy - float(floori(gy)), 0.0, 1.0)
	var xa := ((x0 % _w) + _w) % _w
	var xb := (xa + 1) % _w
	var top := _lum[y0 * _w + xa] * (1.0 - fx) + _lum[y0 * _w + xb] * fx
	var bot := _lum[y1 * _w + xa] * (1.0 - fx) + _lum[y1 * _w + xb] * fx
	return top * (1.0 - fy) + bot * fy


## Repeated 3x3 box blur (x wraps, y clamps) — the low-LOD anti-alias mip.
func _blurred(src: PackedFloat32Array, passes: int) -> PackedFloat32Array:
	var a := src.duplicate()
	var b := PackedFloat32Array()
	b.resize(_w * _h)
	for _p in range(passes):
		for y in range(_h):
			var ym := clampi(y - 1, 0, _h - 1) * _w
			var y0 := y * _w
			var yp := clampi(y + 1, 0, _h - 1) * _w
			for x in range(_w):
				var xm := (x - 1 + _w) % _w
				var xp := (x + 1) % _w
				b[y0 + x] = (a[ym + xm] + a[ym + x] + a[ym + xp]
					+ a[y0 + xm] + a[y0 + x] + a[y0 + xp]
					+ a[yp + xm] + a[yp + x] + a[yp + xp]) / 9.0
		var t := a
		a = b
		b = t
	return a


## Tangent-space hillshade of the baked field -> eyeball craters/basins
## without flying (dev_shots/moon2_bake.png).
func _hillshade(field: PackedFloat32Array, texel: float) -> void:
	var sun := Vector3(0.55, 0.55, 0.35).normalized()
	var sh := Image.create(_w, _h, false, Image.FORMAT_RGB8)
	for y in range(_h):
		var ym := clampi(y - 1, 0, _h - 1) * _w
		var yp := clampi(y + 1, 0, _h - 1) * _w
		for x in range(_w):
			var gx := (field[y * _w + (x + 1) % _w] - field[y * _w + (x - 1 + _w) % _w]) \
				/ (2.0 * texel)
			var gy := (field[yp + x] - field[ym + x]) / (2.0 * texel)
			var n := Vector3(-gx, 1.0, -gy).normalized()
			var s := clampf(n.dot(sun), 0.0, 1.0)
			sh.set_pixel(x, y, Color(s, s, s))
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://dev_shots"))
	sh.save_png(ProjectSettings.globalize_path("res://dev_shots/moon2_bake.png"))
	print("[moon2] hillshade -> dev_shots/moon2_bake.png")
