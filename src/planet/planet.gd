@tool
class_name Planet
extends Node3D
## A full procedural planet: quadtree cube-sphere LOD terrain, ocean sphere,
## raymarched atmosphere and volumetric cloud shells, and a gravity well.
##
## Self-contained: the only things it needs from outside are a camera (for
## LOD focus) registered via set_focus(), and the `sun_dir` global shader
## parameter that main.gd updates. Everything is generated in planet-local
## space, so the node can be moved freely by the floating-origin system
## without invalidating any terrain data. (Do not *rotate* the planet node:
## shaders treat planet-local and world axes as parallel.)

const TERRAIN_SHADER := preload("res://shaders/terrain.gdshader")
const OCEAN_SHADER := preload("res://shaders/ocean.gdshader")
const ATMOSPHERE_SHADER := preload("res://shaders/atmosphere.gdshader")
const ATMOSPHERE_EXT_SHADER := preload("res://shaders/atmosphere_extinction.gdshader")
const CLOUDS_SHADER := preload("res://shaders/clouds.gdshader")

var cfg: PlanetConfig
var gen: TerrainGenerator

var _roots: Array = []
var _queue: Array = []
# In-flight worker builds: {tid, chunk, holder}. Every task MUST eventually be
# reclaimed with wait_for_task_completion 窶・fire-and-forget tasks that
# call_deferred back into the tree corrupt memory in 4.6 (access violation at
# teardown / under churn), and polling+waiting is cleaner thread hygiene anyway.
var _flights: Array = []
var _finished_count: int = 0
var _focus: Node3D = null
var _lod_timer: float = 0.0
var _last_cam_local := Vector3(0, 0, 1e9)

var terrain_material: ShaderMaterial
var ocean_material: ShaderMaterial
var atmo_material: ShaderMaterial
var cloud_material: ShaderMaterial
var _cloud_layers: Array = []      # {mi, mat, mid radius} per deck


func _init(p_cfg: PlanetConfig = null) -> void:
	cfg = p_cfg if p_cfg != null else PlanetConfig.new()
	gen = TerrainGenerator.new(cfg, not _feature_disabled("erosion"))


## DevProbe lookup that is safe in the editor and in --script mode, where
## autoloads do not exist (referencing the autoload identifier directly is
## a compile/runtime error there).
static func _feature_disabled(feature: String) -> bool:
	var ml := Engine.get_main_loop()
	if ml is SceneTree:
		var dp = (ml as SceneTree).root.get_node_or_null("DevProbe")
		if dp != null:
			return dp.is_disabled(feature)
	return false


func _ready() -> void:
	if _feature_disabled("parallel"):
		cfg.max_parallel_builds = 1
	_make_terrain_material()
	if not _feature_disabled("terrain"):
		for f in range(6):
			var root := TerrainChunk.new(f, 0, 0.0, 0.0, 1.0, gen)
			_roots.append(root)
			_request(root)
	if not _feature_disabled("ocean"):
		_make_ocean()
	if not _feature_disabled("atmosphere"):
		_make_atmosphere()
	if not _feature_disabled("clouds"):
		_make_clouds()


func set_focus(node: Node3D) -> void:
	_focus = node


# ------------------------------------------------------------------ gravity

## Gravitational acceleration at a world position (1/r^2, solid-sphere inside).
func gravity_at(world_pos: Vector3) -> Vector3:
	var r := world_pos - global_position
	var d := r.length()
	if d < 1.0:
		return Vector3.ZERO
	var g: float
	if d >= cfg.radius:
		g = cfg.gm / (d * d)
	else:
		g = cfg.gm * d / (cfg.radius * cfg.radius * cfg.radius)
	return -r / d * g


## Metres of air-density altitude; 1.0 at sea level, ~0 in space.
func air_density_at(world_pos: Vector3) -> float:
	var alt := (world_pos - global_position).length() - cfg.radius
	if alt > cfg.atmo_height:
		return 0.0
	return exp(-maxf(alt, 0.0) / cfg.rayleigh_scale_height) \
		* (1.0 - smoothstep(cfg.atmo_height * 0.75, cfg.atmo_height, alt))


## Radius of the solid/liquid surface a body would collide with.
func collision_radius(dir_local: Vector3) -> float:
	return cfg.radius + maxf(gen.height_at(dir_local), 0.0)


func altitude_above_terrain(world_pos: Vector3) -> float:
	var r := world_pos - global_position
	return r.length() - collision_radius(r.normalized())


# ---------------------------------------------------------------------- LOD

func _process(dt: float) -> void:
	# In the editor, follow the editor viewport camera so the LOD terrain
	# streams in around wherever you navigate. (Runtime lookup via
	# get_singleton keeps exported builds parseable.)
	if Engine.is_editor_hint() and Engine.has_singleton("EditorInterface"):
		var ei = Engine.get_singleton("EditorInterface")
		var vp = ei.get_editor_viewport_3d(0)
		if vp != null and vp.get_camera_3d() != null:
			_focus = vp.get_camera_3d()
	_lod_timer -= dt
	if _focus != null and _lod_timer <= 0.0:
		_lod_timer = 0.12
		_last_cam_local = to_local(_focus.global_position)
		for root in _roots:
			_update_lod(root, _last_cam_local)
	_poll_builds()
	_dispatch_builds()
	_sort_cloud_priorities()


## Transparent decks must draw far-to-near: give the layer nearest the
## camera the highest priority (slots 0..1, under the atmosphere's 2/3).
func _sort_cloud_priorities() -> void:
	if _cloud_layers.size() < 2 or _focus == null:
		return
	var cam_r := (_focus.global_position - global_position).length()
	var a: Dictionary = _cloud_layers[0]
	var b: Dictionary = _cloud_layers[1]
	var a_near: bool = absf(cam_r - a.mid) <= absf(cam_r - b.mid)
	(a.mat as ShaderMaterial).render_priority = 1 if a_near else 0
	(b.mat as ShaderMaterial).render_priority = 0 if a_near else 1


func _exit_tree() -> void:
	# Reclaim every worker task before teardown.
	for f in _flights:
		WorkerThreadPool.wait_for_task_completion(f.tid)
	_flights.clear()


func _update_lod(c: TerrainChunk, cam: Vector3) -> void:
	var dist := cam.distance_to(c.center_local)
	var split_d := c.size_m * cfg.split_factor
	var is_split := not c.children.is_empty()
	var want_split := c.depth < cfg.max_lod_depth \
		and (dist < split_d or (is_split and dist < split_d * 1.2))

	if want_split:
		if c.state != TerrainChunk.State.READY:
			_request(c)
			return
		if not is_split:
			c.make_children(gen)
		if c.all_children_ready():
			c.set_visible(false)
			for ch in c.children:
				_update_lod(ch, cam)
		else:
			for ch in c.children:
				_request(ch)
			c.set_visible(true)
			for ch in c.children:
				ch.hide_subtree()
	else:
		if c.state == TerrainChunk.State.READY:
			c.set_visible(true)
			if is_split:
				if dist > split_d * 1.45:
					c.trim_descendants()
				else:
					for ch in c.children:
						ch.hide_subtree()
		else:
			_request(c)


func _request(c: TerrainChunk) -> void:
	if c.state == TerrainChunk.State.EMPTY:
		c.state = TerrainChunk.State.QUEUED
		_queue.append(c)


func _poll_builds() -> void:
	if _flights.is_empty():
		return
	var still: Array = []
	for f in _flights:
		if WorkerThreadPool.is_task_completed(f.tid):
			WorkerThreadPool.wait_for_task_completion(f.tid)
			_finish_chunk(f.chunk, f.holder[0])
		else:
			still.append(f)
	_flights = still


func _dispatch_builds() -> void:
	while _flights.size() < cfg.max_parallel_builds and not _queue.is_empty():
		var best_i := 0
		var best_score := INF
		for i in range(_queue.size()):
			var q: TerrainChunk = _queue[i]
			if q.dropped:
				continue
			var score := _last_cam_local.distance_to(q.center_local) / q.size_m
			if score < best_score:
				best_score = score
				best_i = i
		var c: TerrainChunk = _queue.pop_at(best_i)
		if c.dropped:
			continue
		c.state = TerrainChunk.State.BUILDING
		var params := {
			"face": c.face, "ou": c.ou, "ov": c.ov, "size": c.size,
			"res": cfg.chunk_resolution, "radius": cfg.radius, "gen": gen,
			"spacing": c.size_m / float(cfg.chunk_resolution),
		}
		# The worker touches only ChunkMesher (static, pure) and its private
		# holder array; the main thread reads the holder after the wait.
		var holder: Array = []
		var tid := WorkerThreadPool.add_task(ChunkMesher.build_into.bind(params, holder))
		_flights.append({"tid": tid, "chunk": c, "holder": holder})


func _finish_chunk(c: TerrainChunk, result: Dictionary) -> void:
	if c.dropped:
		return
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = result.verts
	arrays[Mesh.ARRAY_NORMAL] = result.norms
	arrays[Mesh.ARRAY_INDEX] = result.indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, terrain_material)
	if c.mesh_instance == null:
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.visible = false
		add_child(mi)
		c.mesh_instance = mi
	else:
		c.mesh_instance.mesh = mesh
	c.state = TerrainChunk.State.READY
	if _feature_disabled("parallel"):
		print("[planet] <- ready f%d d%d (%d built)" % [c.face, c.depth, _finished_count])
	_finished_count += 1


# ---------------------------------------------------------------- materials

func _make_terrain_material() -> void:
	terrain_material = build_terrain_material(cfg, gen)


## Also used by the terrain lab (scenes/lab.tscn) so its single-mesh test
## surface gets the exact shading the game uses.
static func build_terrain_material(p_cfg: PlanetConfig, p_gen: TerrainGenerator) -> ShaderMaterial:
	var cfg := p_cfg
	var gen := p_gen
	var terrain_material := ShaderMaterial.new()
	terrain_material.shader = TERRAIN_SHADER
	var macro := NoiseTexture3D.new()
	macro.width = 64
	macro.height = 64
	macro.depth = 64
	macro.seamless = true
	var mn := FastNoiseLite.new()
	mn.seed = cfg.terrain_seed + 777
	mn.frequency = 0.06
	mn.fractal_octaves = 3
	macro.noise = mn
	terrain_material.set_shader_parameter("planet_radius", cfg.radius)
	terrain_material.set_shader_parameter("snow_base", cfg.max_mountain_height * 0.55)
	terrain_material.set_shader_parameter("macro_noise", macro)

	# Metre-scale surface normal detail (rock striation / grass clumping).
	var dn := NoiseTexture2D.new()
	dn.width = 512
	dn.height = 512
	dn.seamless = true
	dn.as_normal_map = true
	dn.bump_strength = 7.0
	var dnn := FastNoiseLite.new()
	dnn.seed = cfg.terrain_seed + 808
	dnn.noise_type = FastNoiseLite.TYPE_SIMPLEX
	dnn.fractal_type = FastNoiseLite.FRACTAL_FBM
	dnn.fractal_octaves = 5
	dnn.frequency = 0.018
	dn.noise = dnn
	terrain_material.set_shader_parameter("detail_normal", dn)

	# Finer second layer: ~0.9 m features for landing/walking range.
	var dn2 := NoiseTexture2D.new()
	dn2.width = 512
	dn2.height = 512
	dn2.seamless = true
	dn2.as_normal_map = true
	dn2.bump_strength = 5.0
	var dnn2 := FastNoiseLite.new()
	dnn2.seed = cfg.terrain_seed + 809
	dnn2.noise_type = FastNoiseLite.TYPE_SIMPLEX
	dnn2.fractal_type = FastNoiseLite.FRACTAL_FBM
	dnn2.fractal_octaves = 4
	dnn2.frequency = 0.045
	dn2.noise = dnn2
	terrain_material.set_shader_parameter("detail_normal2", dn2)

	# Baked hydraulic-erosion layer -> shader maps (if the bake exists).
	if gen.patches.size() > 0:
		var p1: ErosionPatch = gen.patches[0]
		terrain_material.set_shader_parameter("erosion_on", true)
		terrain_material.set_shader_parameter("erosion_tex", p1.make_shader_texture())
		terrain_material.set_shader_parameter("e_center", p1.center)
		terrain_material.set_shader_parameter("e_t1", p1.t1)
		terrain_material.set_shader_parameter("e_t2", p1.t2)
		terrain_material.set_shader_parameter("e_extent", p1.extent_m)
	if gen.patches.size() > 1:
		var p2: ErosionPatch = gen.patches[1]
		terrain_material.set_shader_parameter("erosion_on2", true)
		terrain_material.set_shader_parameter("erosion_tex2", p2.make_shader_texture())
		terrain_material.set_shader_parameter("e_center2", p2.center)
		terrain_material.set_shader_parameter("e_t1_2", p2.t1)
		terrain_material.set_shader_parameter("e_t2_2", p2.t2)
		terrain_material.set_shader_parameter("e_extent2", p2.extent_m)
	return terrain_material


func _make_ocean() -> void:
	ocean_material = ShaderMaterial.new()
	ocean_material.shader = OCEAN_SHADER
	var nm := NoiseTexture2D.new()
	nm.width = 512
	nm.height = 512
	nm.seamless = true
	nm.as_normal_map = true
	nm.bump_strength = 6.0
	var wn := FastNoiseLite.new()
	wn.seed = cfg.terrain_seed + 555
	wn.frequency = 0.012
	wn.fractal_octaves = 4
	nm.noise = wn
	ocean_material.set_shader_parameter("wave_normals", nm)
	ocean_material.set_shader_parameter("planet_radius", cfg.radius)
	# Priority slots: ocean -1, cloud layers 0..1 (sorted per frame),
	# atmosphere extinction 2, atmosphere inscatter 3.
	_make_shell("Ocean", cfg.radius, ocean_material, -1, 256, 128)


func _make_atmosphere() -> void:
	# Two shells: multiplicative extinction first (priority 2), additive
	# in-scatter on top (priority 3). See the shader headers. Both use the
	# VISUAL atmosphere profile (taller than the flight one), with beta
	# scaled by the scale-height ratio so the zenith column stays the same
	# brightness while the sky now extends high enough to never show a black
	# starfield cone at the altitudes you fly through.
	var av_radius := cfg.atmo_visual_radius
	var hr := cfg.rayleigh_scale_height_visual
	var hm := cfg.mie_scale_height_visual
	var k := 320.0 / hr                            # keep beta*H ~ constant
	var beta_ray := Vector3(0.000023, 0.000054, 0.000132) * k
	var beta_mie := 0.00005 * k
	var beta_ozone := Vector3(0.000030, 0.000085, 0.000004) * k

	var ext := ShaderMaterial.new()
	ext.shader = ATMOSPHERE_EXT_SHADER
	ext.set_shader_parameter("planet_radius", cfg.radius)
	ext.set_shader_parameter("atmo_radius", av_radius)
	ext.set_shader_parameter("h_rayleigh", hr)
	ext.set_shader_parameter("h_mie", hm)
	ext.set_shader_parameter("beta_ray", beta_ray)
	ext.set_shader_parameter("beta_mie", beta_mie)
	ext.set_shader_parameter("beta_ozone", beta_ozone)
	# Shell MESHES are 5% larger than the analytic radii the shaders march
	# against: rays missing the analytic sphere discard, so the low-poly
	# mesh silhouette (straight triangle edges!) can never clip the volume.
	_make_shell("AtmosphereExtinction", av_radius * 1.05, ext, 2, 96, 48)

	atmo_material = ShaderMaterial.new()
	atmo_material.shader = ATMOSPHERE_SHADER
	atmo_material.set_shader_parameter("planet_radius", cfg.radius)
	atmo_material.set_shader_parameter("atmo_radius", av_radius)
	atmo_material.set_shader_parameter("h_rayleigh", hr)
	atmo_material.set_shader_parameter("h_mie", hm)
	atmo_material.set_shader_parameter("beta_ray", beta_ray)
	atmo_material.set_shader_parameter("beta_mie", beta_mie)
	atmo_material.set_shader_parameter("beta_ozone", beta_ozone)
	atmo_material.set_shader_parameter("sun_intensity", cfg.sun_intensity)
	_make_shell("Atmosphere", av_radius * 1.05, atmo_material, 3, 96, 48)


func _make_clouds() -> void:
	var base := make_cloud_base_texture(cfg.terrain_seed)
	var detail := make_cloud_detail_texture(cfg.terrain_seed)
	for layer in cfg.cloud_layers:
		var type_name: String = layer.get("type", "cumulus")
		var mat := ShaderMaterial.new()
		mat.shader = CLOUDS_SHADER
		mat.set_shader_parameter("noise_base", base)
		mat.set_shader_parameter("noise_detail", detail)
		mat.set_shader_parameter("planet_radius", cfg.radius)
		CloudPresets.apply(mat, type_name, cfg.radius, layer)
		var preset := CloudPresets.get_preset(type_name)
		var inner: float = layer.get("inner", preset.inner)
		var outer: float = layer.get("outer", preset.outer)
		var mi := _make_shell("Clouds_" + type_name,
			(cfg.radius + outer) * 1.05, mat, 1, 64, 32)
		_cloud_layers.append({
			"mi": mi, "mat": mat, "mid": cfg.radius + (inner + outer) * 0.5,
		})
		if cloud_material == null:
			cloud_material = mat


## Shared by the cloud lab so previews use identical textures.
static func make_cloud_base_texture(seed_v: int) -> NoiseTexture3D:
	var base := NoiseTexture3D.new()
	base.width = 128
	base.height = 128
	base.depth = 128
	base.seamless = true
	var bn := FastNoiseLite.new()
	bn.seed = seed_v + 901
	bn.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	bn.fractal_type = FastNoiseLite.FRACTAL_FBM
	bn.fractal_octaves = 5
	bn.frequency = 0.03
	base.noise = bn
	return base


static func make_cloud_detail_texture(seed_v: int) -> NoiseTexture3D:
	var detail := NoiseTexture3D.new()
	detail.width = 64
	detail.height = 64
	detail.depth = 64
	detail.seamless = true
	detail.invert = true
	var dn := FastNoiseLite.new()
	dn.seed = seed_v + 902
	dn.noise_type = FastNoiseLite.TYPE_CELLULAR
	dn.cellular_return_type = FastNoiseLite.RETURN_DISTANCE
	dn.frequency = 0.09
	detail.noise = dn
	return detail


func _make_shell(shell_name: String, r: float, mat: ShaderMaterial,
		priority: int, segments: int, rings: int) -> MeshInstance3D:
	var sphere := SphereMesh.new()
	sphere.radius = r
	sphere.height = r * 2.0
	sphere.radial_segments = segments
	sphere.rings = rings
	var mi := MeshInstance3D.new()
	mi.name = shell_name
	mi.mesh = sphere
	mat.render_priority = priority
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	return mi
