extends SceneTree
## Offline GLOBAL terrain-relief NORMAL bake (run once, commit the .res):
##   godot --headless --path . --script tools/bake_terrain_normal.gd -- --width=4096 --shot
##
## The LOD terrain mesh goes coarse with distance and the metre-scale detail
## normal fades by ~1.7 km, so from altitude distant terrain shades FLAT. This
## bakes the terrain's REAL relief into a global equirectangular NORMAL map
## (planet-local normals, sampled by direction in terrain.gdshader exactly like
## CraterField). The coarse distant mesh is then shaded with these normals -> it
## shows the real ridges/relief without any extra geometry (one texture sample).
##
## The normal is a Nyquist-FILTERED finite difference (eps + height_at spacing ~=
## one texel) so it carries 10-50 m meso-relief, not sub-texel detail that would
## shimmer at distance. Output: an ImageTexture (RGB8 + mipmaps) ->
## res://data/terrain_normal.res, loaded in Planet.build_terrain_material().
## --shot writes a sun hillshade to dev_shots/terrain_normal_bake.png.
##
## RE-BAKE if the terrain seed/noise changes — the map is tied to height_at().

const CONFIG_PATH := "res://data/default_planet.tres"
const OUT_PATH := "res://data/terrain_normal.res"

var width := 4096                  # equator texels (height = width/2)
var want_shot := false
var out_path := OUT_PATH


func _init() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--width="):
			width = int(arg.get_slice("=", 1))
		elif arg.begins_with("--out="):
			out_path = arg.get_slice("=", 1)
		elif arg == "--shot":
			want_shot = true

	var cfg: PlanetConfig = load(CONFIG_PATH) if ResourceLoader.exists(CONFIG_PATH) else PlanetConfig.new()
	var gen := TerrainGenerator.new(cfg, true)   # erosion on, exactly like the game
	var radius: float = cfg.radius
	var w := width
	var h := width / 2
	var texel := TAU * radius / float(w)         # ground metres per equator texel
	print("[tnorm] radius %.0fm  grid %dx%d  texel ~%.1fm" % [radius, w, h, texel])

	var img := Image.create(w, h, false, Image.FORMAT_RGB8)
	var t0 := Time.get_ticks_msec()
	for y in range(h):
		for x in range(w):
			var dir := CraterField.texel_dir(x, y, w, h)
			var n := _macro_normal(gen, dir, radius, texel)
			img.set_pixel(x, y, Color(n.x * 0.5 + 0.5, n.y * 0.5 + 0.5, n.z * 0.5 + 0.5))
		if y % 128 == 0:
			print("[tnorm] row %d/%d  (%.0fs)" % [y, h, (Time.get_ticks_msec() - t0) / 1000.0])
	print("[tnorm] baked in %.0fs" % [(Time.get_ticks_msec() - t0) / 1000.0])

	img.generate_mipmaps()                       # free far-distance anti-aliasing
	var tex := ImageTexture.create_from_image(img)
	var err := ResourceSaver.save(tex, out_path)
	print("[tnorm] saved %s (err %d)" % [out_path, err])

	if want_shot:
		_hillshade(img, w, h)
	quit(0)


## Nyquist-filtered outward surface normal at a direction (planet-local). Same
## finite-difference scheme as TerrainGenerator.surface_normal, but with eps AND
## the height_at spacing set to ~one texel so sub-texel detail is filtered out
## (no shimmer when this map shades the distant terrain).
func _macro_normal(gen: TerrainGenerator, dir: Vector3, radius: float, texel: float) -> Vector3:
	var t := dir.cross(Vector3.UP)
	if t.length_squared() < 1e-6:
		t = dir.cross(Vector3.RIGHT)
	t = t.normalized()
	var b := dir.cross(t).normalized()
	var e := texel / radius
	var p0 := (dir + t * e).normalized()
	var p1 := (dir - t * e).normalized()
	var p2 := (dir + b * e).normalized()
	var p3 := (dir - b * e).normalized()
	var r0 := radius + gen.height_at(p0, texel)
	var r1 := radius + gen.height_at(p1, texel)
	var r2 := radius + gen.height_at(p2, texel)
	var r3 := radius + gen.height_at(p3, texel)
	var dt := p0 * r0 - p1 * r1
	var db := p2 * r2 - p3 * r3
	var n := db.cross(dt).normalized()
	if n.dot(dir) < 0.0:
		n = -n
	return n


## Sun-lit grayscale hillshade of the baked normals -> verify relief WITHOUT
## flying. The lit hemisphere shows mountain/ridge relief as brightness; the dark
## hemisphere is black (the planet's own night side).
func _hillshade(img: Image, w: int, h: int) -> void:
	var sun := Vector3(0.5, 0.45, 0.74).normalized()
	var sh := Image.create(w, h, false, Image.FORMAT_RGB8)
	for y in range(h):
		for x in range(w):
			var c := img.get_pixel(x, y)
			var n := Vector3(c.r * 2.0 - 1.0, c.g * 2.0 - 1.0, c.b * 2.0 - 1.0)
			var s := clampf(n.dot(sun), 0.0, 1.0)
			sh.set_pixel(x, y, Color(s, s, s))
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://dev_shots"))
	sh.save_png(ProjectSettings.globalize_path("res://dev_shots/terrain_normal_bake.png"))
	print("[tnorm] hillshade -> dev_shots/terrain_normal_bake.png")
