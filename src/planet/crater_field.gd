@tool
class_name CraterField
extends Resource
## Baked impact-crater displacement for a whole body (see tools/bake_craters.gd).
## Unlike the LOCAL erosion patches this is a GLOBAL field: an equirectangular
## (lon/lat) map of crater height displacement in metres, added on top of the
## base relief inside TerrainGenerator.height_at(). Read-only at runtime ->
## thread-safe (sampled from mesher worker threads).
##
## Why equirectangular and not cube-sphere: the baker stamps craters by walking
## a lon/lat bounding box around each impact and computing the true great-circle
## distance to its centre, so map distortion never affects crater shape — only
## texel density. The ±Y poles are the singularity (a moon has no real poles, so
## the mild pole stretch is invisible in practice).

@export var width: int = 0                       # texels around the equator (lon)
@export var height: int = 0                      # texels pole-to-pole (lat) = width/2
@export var radius: float = 0.0                  # body radius this was baked for
## Displacement in metres (negative = excavated bowl, positive = rim/ejecta/peak).
@export var field: PackedFloat32Array = PackedFloat32Array()
## Extra-blurred mip for low-LOD chunks (anti-aliasing, like ErosionPatch).
@export var field_coarse: PackedFloat32Array = PackedFloat32Array()

const RUNTIME_PATH := "res://data/crater_field.res"


## Planet-local unit direction for texel centre (x,y). Shared by the baker so
## bake and sample use the EXACT same parameterisation (geometry always lines up).
static func texel_dir(x: int, y: int, w: int, h: int) -> Vector3:
	var lon := (float(x) + 0.5) / float(w) * TAU - PI
	var lat := (float(y) + 0.5) / float(h) * PI - PI * 0.5
	var cl := cos(lat)
	return Vector3(cl * cos(lon), sin(lat), cl * sin(lon))


## Inverse map: unit direction -> fractional texel coords (x wraps, y clamps).
static func dir_to_texel(dir: Vector3, w: int, h: int) -> Vector2:
	var lon := atan2(dir.z, dir.x)               # [-PI, PI]
	var lat := asin(clampf(dir.y, -1.0, 1.0))    # [-PI/2, PI/2]
	var gx := (lon + PI) / TAU * float(w) - 0.5
	var gy := (lat + PI * 0.5) / PI * float(h) - 0.5
	return Vector2(gx, gy)


## Bilinear crater displacement (metres) for a direction. Longitude wraps,
## latitude clamps at the poles. Hot path: called per vertex on mesher threads.
func sample(dir: Vector3, coarse: bool = false) -> float:
	if width <= 0:
		return 0.0
	var arr := field
	if coarse and not field_coarse.is_empty():
		arr = field_coarse
	var g := dir_to_texel(dir, width, height)
	var x0 := floori(g.x)
	var y0 := clampi(floori(g.y), 0, height - 1)
	var y1 := clampi(y0 + 1, 0, height - 1)
	var fx := g.x - float(x0)
	var fy := g.y - float(floori(g.y))
	var xa := ((x0 % width) + width) % width     # wrap longitude
	var xb := (xa + 1) % width
	var r0 := y0 * width
	var r1 := y1 * width
	var top := arr[r0 + xa] * (1.0 - fx) + arr[r0 + xb] * fx
	var bot := arr[r1 + xa] * (1.0 - fx) + arr[r1 + xb] * fx
	return top * (1.0 - fy) + bot * fy
