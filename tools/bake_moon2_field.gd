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

var amp := 260.0                  # full black->white span in metres (±130 m)
var want_shot := false

var _w := 0
var _h := 0
var _lum := PackedFloat32Array()


func _init() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--amp="):
			amp = float(arg.get_slice("=", 1))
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
			field[y * _w + x] = (l - 0.5) * amp * mod \
				+ a1.get_noise_3dv(p) * 10.0 + a2.get_noise_3dv(p) * 3.0
	print("[moon2] field baked in %.1fs" % [(Time.get_ticks_msec() - t0) / 1000.0])

	var lo := field[0]
	var hi := field[0]
	for v in field:
		lo = minf(lo, v)
		hi = maxf(hi, v)
	print("[moon2] displacement range %.1f .. %.1f m" % [lo, hi])

	# "Gardening" blur on the MAIN field (like the crater bake): single-texel
	# extremes in the source map are ±130 m swings over one 11 m texel, which
	# bilinear renders as NEEDLE spikes. Two 3x3 passes (~22 m low-pass) round
	# them off while craters wider than a few texels survive.
	field = _blurred(field, 2)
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
