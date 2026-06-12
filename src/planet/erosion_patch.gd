@tool
class_name ErosionPatch
extends Resource
## Baked result of the droplet hydraulic-erosion simulation for one terrain
## region (see tools/bake_erosion.gd). Stores the height delta applied inside
## TerrainGenerator.height_at() plus the flow/deposit/erosion maps the
## terrain shader uses to place streams, wet banks, sediment vegetation and
## stripped rock. All arrays are read-only at runtime -> thread-safe.
##
## Mapping: exponential map on the sphere around `center` with tangent frame
## (t1, t2). A direction maps to metres via  m = R * theta/sin(theta) *
## (dot(dir,t1), dot(dir,t2)), theta = acos(dot(dir,center)) 窶・the exact same
## function is used by the baker, the height function and the shader, so
## geometry and shading always line up.

@export var grid_n: int = 0
@export var extent_m: float = 0.0          # half-size of the patch, metres
@export var center: Vector3 = Vector3.UP
@export var t1: Vector3 = Vector3.RIGHT
@export var t2: Vector3 = Vector3.BACK
@export var delta: PackedFloat32Array = PackedFloat32Array()    # ABSOLUTE height
                                   # (m above sea level) of the relaxed,
                                   # eroded surface 窶・not a difference. The
                                   # runtime blends toward it by mask, so no
                                   # base-terrain cancellation can ever break.
@export var delta_coarse: PackedFloat32Array = PackedFloat32Array()  # extra-blurred
                                   # mip for low-LOD chunks (anti-aliasing)
@export var flow: PackedFloat32Array = PackedFloat32Array()     # log-normalized 0..1
@export var deposit: PackedFloat32Array = PackedFloat32Array()  # normalized 0..1
@export var erosion: PackedFloat32Array = PackedFloat32Array()  # normalized 0..1
@export var mask: PackedFloat32Array = PackedFloat32Array()     # edge fade 0..1

const RUNTIME_PATH := "res://data/erosion_patch.res"


## Quick reject dot threshold for height_at.
var cos_cull: float:
	get:
		return cos(extent_m * 1.6 / 6000.0)


## Bilinear (absolute height m, flow 0..1, blend mask 0..1) for a direction.
## Returns (0,0,0) outside the patch. Hot path: called from mesher threads.
func sample_habs_flow_mask(dir: Vector3, radius: float, coarse: bool = false) -> Vector3:
	var ct := dir.dot(center)
	if ct < cos_cull:
		return Vector3.ZERO
	var arr := delta
	if coarse and not delta_coarse.is_empty():
		arr = delta_coarse
	var th := acos(clampf(ct, -1.0, 1.0))
	var k := 1.0 if th < 1e-5 else th / sin(th)
	var s := k * radius
	var mx := dir.dot(t1) * s
	var my := dir.dot(t2) * s
	var half := extent_m
	var gx := (mx + half) / (2.0 * half) * float(grid_n - 1)
	var gy := (my + half) / (2.0 * half) * float(grid_n - 1)
	if gx < 0.0 or gy < 0.0 or gx > float(grid_n - 2) or gy > float(grid_n - 2):
		return Vector3.ZERO
	var xi := int(gx)
	var yi := int(gy)
	var fx := gx - float(xi)
	var fy := gy - float(yi)
	var i00 := yi * grid_n + xi
	var w00 := (1.0 - fx) * (1.0 - fy)
	var w10 := fx * (1.0 - fy)
	var w01 := (1.0 - fx) * fy
	var w11 := fx * fy
	return Vector3(
		arr[i00] * w00 + arr[i00 + 1] * w10
			+ arr[i00 + grid_n] * w01 + arr[i00 + grid_n + 1] * w11,
		flow[i00] * w00 + flow[i00 + 1] * w10
			+ flow[i00 + grid_n] * w01 + flow[i00 + grid_n + 1] * w11,
		mask[i00] * w00 + mask[i00 + 1] * w10
			+ mask[i00 + grid_n] * w01 + mask[i00 + grid_n + 1] * w11)


## Forward exponential map: patch-plane metres -> planet-local direction.
static func exp_map(p_center: Vector3, p_t1: Vector3, p_t2: Vector3,
		mx: float, my: float, radius: float) -> Vector3:
	var d := sqrt(mx * mx + my * my)
	if d < 1e-6:
		return p_center
	var th := d / radius
	var u := p_t1 * (mx / d) + p_t2 * (my / d)
	return (p_center * cos(th) + u * sin(th)).normalized()


## RGBA8 texture for the terrain shader: R=flow, G=deposit, B=erosion, A=mask.
func make_shader_texture() -> ImageTexture:
	var img := Image.create(grid_n, grid_n, false, Image.FORMAT_RGBA8)
	for y in range(grid_n):
		var row := y * grid_n
		for x in range(grid_n):
			var i := row + x
			img.set_pixel(x, y, Color(flow[i], deposit[i], erosion[i], mask[i]))
	var tex := ImageTexture.create_from_image(img)
	return tex
