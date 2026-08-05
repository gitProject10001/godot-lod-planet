extends SceneTree
## Turn a photographic regolith close-up into the two textures the terrain
## shader wants (run once, commit the .res files):
##   godot --headless --path . --script tools/bake_regolith_tex.gd -- --shot
##
## Source: assets/moon2_regolith.png — a grayscale surface photo, read as a
## HEIGHT field (bright = raised). Produces:
##   data/moon2_regolith.res    grain/height  -> detail_albedo(2)
##   data/moon2_regolith_n.res  normal map    -> detail_normal(2)
## They are baked from the SAME image so the colour mottling lines up with the
## bumps (raised = lighter), which is the correlation terrain.gdshader assumes.
##
## Two conditioning steps matter for a PHOTO (procedural noise needs neither):
##  - SEAMLESS wrap: the shader tiles this triplanar, so opposite edges are
##    cross-faded into each other; a raw photo would show a hard seam grid.
##  - HIGH-PASS: a photo carries its own broad lighting gradient. Left in, that
##    low frequency reappears as blotches at every tile. Only the fine grain is
##    wanted — the macro shape comes from the terrain itself.
## Visible repetition is broken at RUNTIME by `detail_notile` in the shader.

const SRC := "res://assets/moon2_regolith.png"
const OUT_H := "res://data/moon2_regolith.res"
const OUT_N := "res://data/moon2_regolith_n.res"

var blend := 0.18           # seamless cross-fade width, fraction of the image
var highpass := 26          # blur passes defining the broad lighting to remove
var strength := 2.4         # normal-map slope gain
var want_shot := false

var _w := 0
var _h := 0


func _init() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--strength="):
			strength = float(arg.get_slice("=", 1))
		elif arg == "--shot":
			want_shot = true

	var img := Image.load_from_file(ProjectSettings.globalize_path(SRC))
	if img == null:
		push_error("[regolith] cannot load " + SRC + " — save the texture there first")
		quit(1)
		return
	_w = img.get_width()
	_h = img.get_height()
	print("[regolith] src %dx%d" % [_w, _h])

	var hgt := PackedFloat32Array()
	hgt.resize(_w * _h)
	for y in range(_h):
		for x in range(_w):
			hgt[y * _w + x] = img.get_pixel(x, y).r

	hgt = _high_pass(hgt)
	hgt = _make_seamless(hgt)
	# Renormalise to 0..1 so the shader's (value - 0.5) grain term is centred.
	var lo := hgt[0]
	var hi := hgt[0]
	for v in hgt:
		lo = minf(lo, v)
		hi = maxf(hi, v)
	var span := maxf(hi - lo, 0.0001)
	for i in range(hgt.size()):
		hgt[i] = (hgt[i] - lo) / span
	print("[regolith] height conditioned (high-pass %d, seamless %.0f%%)" % [highpass, blend * 100.0])

	var himg := Image.create(_w, _h, false, Image.FORMAT_R8)
	for y in range(_h):
		for x in range(_w):
			var v := hgt[y * _w + x]
			himg.set_pixel(x, y, Color(v, v, v))
	himg.generate_mipmaps()
	print("[regolith] saved %s (err %d)"
		% [OUT_H, ResourceSaver.save(ImageTexture.create_from_image(himg), OUT_H)])

	# Normal map: central-difference slopes of the conditioned height, packed the
	# way tri_n() unpacks (RG = xy * 2 - 1). Wraps, matching the seamless height.
	var nimg := Image.create(_w, _h, false, Image.FORMAT_RGB8)
	for y in range(_h):
		var ym := ((y - 1) + _h) % _h
		var yp := (y + 1) % _h
		for x in range(_w):
			var xm := ((x - 1) + _w) % _w
			var xp := (x + 1) % _w
			var gx := (hgt[y * _w + xp] - hgt[y * _w + xm]) * strength
			var gy := (hgt[yp * _w + x] - hgt[ym * _w + x]) * strength
			nimg.set_pixel(x, y, Color(clampf(-gx * 0.5 + 0.5, 0.0, 1.0),
				clampf(-gy * 0.5 + 0.5, 0.0, 1.0), 1.0))
	nimg.generate_mipmaps()
	print("[regolith] saved %s (err %d)"
		% [OUT_N, ResourceSaver.save(ImageTexture.create_from_image(nimg), OUT_N)])

	if want_shot:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://dev_shots"))
		himg.save_png(ProjectSettings.globalize_path("res://dev_shots/regolith_height.png"))
		nimg.save_png(ProjectSettings.globalize_path("res://dev_shots/regolith_normal.png"))
		print("[regolith] previews -> dev_shots/regolith_height.png, regolith_normal.png")
	quit(0)


## Subtract the broad lighting gradient, keeping the fine grain (see header).
func _high_pass(src: PackedFloat32Array) -> PackedFloat32Array:
	var low := _blurred(src, highpass)
	var out := PackedFloat32Array()
	out.resize(src.size())
	for i in range(src.size()):
		out[i] = src[i] - low[i] + 0.5
	return out


## Cross-fade opposite edges into each other so the tile wraps without a seam.
func _make_seamless(src: PackedFloat32Array) -> PackedFloat32Array:
	var out := src.duplicate()
	var bw := int(float(_w) * blend)
	var bh := int(float(_h) * blend)
	for y in range(_h):
		for i in range(bw):
			var t := float(i) / float(bw) * 0.5          # 0.5 -> 0 across the band
			var a := src[y * _w + i]
			var b := src[y * _w + ((i + _w - bw) % _w)]  # matching band at the far edge
			out[y * _w + i] = lerpf(a, b, 0.5 - t)
	for x in range(_w):
		for j in range(bh):
			var t2 := float(j) / float(bh) * 0.5
			var a2 := out[j * _w + x]
			var b2 := out[((j + _h - bh) % _h) * _w + x]
			out[j * _w + x] = lerpf(a2, b2, 0.5 - t2)
	return out


## Repeated 3x3 box blur, wrapping on both axes (the texture tiles).
func _blurred(src: PackedFloat32Array, passes: int) -> PackedFloat32Array:
	var a := src.duplicate()
	var b := PackedFloat32Array()
	b.resize(_w * _h)
	for _p in range(passes):
		for y in range(_h):
			var ym := (((y - 1) + _h) % _h) * _w
			var y0 := y * _w
			var yp := ((y + 1) % _h) * _w
			for x in range(_w):
				var xm := ((x - 1) + _w) % _w
				var xp := (x + 1) % _w
				b[y0 + x] = (a[ym + xm] + a[ym + x] + a[ym + xp]
					+ a[y0 + xm] + a[y0 + x] + a[y0 + xp]
					+ a[yp + xm] + a[yp + x] + a[yp + xp]) / 9.0
		var t := a
		a = b
		b = t
	return a
