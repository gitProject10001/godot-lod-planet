@tool
class_name GodRaysEffect
extends CompositorEffect
## Screen-space crepuscular rays as a CompositorEffect.
##
## Deliberately minimal: it borrows only the "radial-blur the depth buffer
## toward the sun" idea from the pink-arcana / ARez lens-effects addon and
## drops everything else (base class, scene-data UBO, flare code). All shader
## parameters travel in a single push constant, so there is no uniform-buffer
## alignment machinery to maintain.
##
## main.gd creates one of these, drops it on the WorldEnvironment's Compositor,
## and feeds `sun_uv` / `dir_sign` every frame (see _update_god_rays there).

const SHADER_PATH := "res://shaders/god_rays.glsl"

# --- Live inputs, written from the main thread each frame ---------------------
## Sun position in [0,1] screen space (0.5,0.5 = centre).
var sun_uv := Vector2(0.5, 0.5)
## dot(camera_forward, sun_dir): >0 when the sun is in front of the camera.
var dir_sign := 1.0

# --- Tunables ----------------------------------------------------------------
@export var tint := Color(1.0, 0.93, 0.82)    ## Ray colour (warm sunlight).
@export_range(0.0, 3.0) var strength := 0.42   ## Overall ray brightness.
@export_range(0.0, 1.0) var density := 0.92    ## Sample spread toward the sun.
@export_range(0.0, 1.0) var decay := 0.975     ## Per-step weight falloff.
@export_range(0.0, 2.0) var weight := 0.5      ## Scales accumulated visibility.
@export_range(0.0, 3.0) var exposure := 1.0    ## Final multiplier.
@export_range(8, 128) var sample_count := 64   ## Quality vs. cost of the blur.
## Rays only appear when looking near the sun. They start fading in once the
## view is within `cone_outer_deg` of the sun and reach full strength within
## `cone_inner_deg` — a narrow cone keeps the effect off most of the time.
@export_range(0.0, 90.0) var cone_outer_deg := 26.0
@export_range(0.0, 90.0) var cone_inner_deg := 9.0

var _rd: RenderingDevice
var _shader: RID
var _pipeline: RID
var _sampler: RID
var _time := 0.0


func _init() -> void:
	effect_callback_type = CompositorEffect.EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
	RenderingServer.call_on_render_thread(_init_render)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _rd != null:
		for rid in [_pipeline, _shader, _sampler]:
			if rid.is_valid():
				_rd.free_rid(rid)


func _init_render() -> void:
	_rd = RenderingServer.get_rendering_device()
	if _rd == null:
		return

	var ss := RDSamplerState.new()
	ss.min_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	ss.mag_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
	ss.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	ss.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	_sampler = _rd.sampler_create(ss)

	var file := load(SHADER_PATH) as RDShaderFile
	if file == null:
		push_error("[GodRays] cannot load %s" % SHADER_PATH)
		return
	var spirv := file.get_spirv()
	_shader = _rd.shader_create_from_spirv(spirv)
	_pipeline = _rd.compute_pipeline_create(_shader)


func _render_callback(p_type: int, p_data: RenderData) -> void:
	if _rd == null or p_type != effect_callback_type or not _pipeline.is_valid():
		return
	var buffers := p_data.get_render_scene_buffers() as RenderSceneBuffersRD
	if buffers == null:
		return
	var size := buffers.get_internal_size()
	if size.x == 0 or size.y == 0:
		return

	_time += 0.016
	var x_groups := int((size.x - 1) / 16 + 1)
	var y_groups := int((size.y - 1) / 16 + 1)

	# dir_sign is cos(view→sun angle). Sharpen it into a narrow angular window so
	# the rays are absent unless the sun is close to the centre of the view. When
	# the sun is off-cone (or behind the camera) the gate is 0 and the shader
	# early-outs, leaving the frame untouched.
	var cos_outer := cos(deg_to_rad(cone_outer_deg))
	var cos_inner := cos(deg_to_rad(cone_inner_deg))
	var gate := smoothstep(cos_outer, cos_inner, dir_sign)

	# Push constant: order and count must match the Params block in god_rays.glsl.
	# 16 floats = 64 bytes (a multiple of 16, so no padding surprises).
	var push := PackedFloat32Array([
		tint.r, tint.g, tint.b, strength,   # vec4 tint (a = strength)
		sun_uv.x, sun_uv.y,                 # vec2 sun_uv
		float(size.x), float(size.y),       # vec2 resolution
		gate,                               # angular cone gate (was raw dir_sign)
		density,
		decay,
		weight,
		exposure,
		float(sample_count),
		_time,
		0.0,                                # _pad
	])
	var push_bytes := push.to_byte_array()

	for view in buffers.get_view_count():
		var color := buffers.get_color_layer(view)
		var depth := buffers.get_depth_layer(view)

		var u_color := RDUniform.new()
		u_color.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		u_color.binding = 0
		u_color.add_id(color)

		var u_depth := RDUniform.new()
		u_depth.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		u_depth.binding = 1
		u_depth.add_id(_sampler)
		u_depth.add_id(depth)

		var uset := UniformSetCacheRD.get_cache(_shader, 0, [u_color, u_depth])

		var cl := _rd.compute_list_begin()
		_rd.compute_list_bind_compute_pipeline(cl, _pipeline)
		_rd.compute_list_bind_uniform_set(cl, uset, 0)
		_rd.compute_list_set_push_constant(cl, push_bytes, push_bytes.size())
		_rd.compute_list_dispatch(cl, x_groups, y_groups, 1)
		_rd.compute_list_end()
