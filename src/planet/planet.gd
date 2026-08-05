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
const GRASS_SHADER := preload("res://shaders/grass.gdshader")
const ROCK_SHADER := preload("res://shaders/rock.gdshader")
const CONTACT_SHADER := preload("res://shaders/contact_shadow.gdshader")
const RING_SHADER := preload("res://shaders/ring.gdshader")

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
var ring_field: RingField = null      # streamed fly-through asteroid ring
var _lod_timer: float = 0.0
var _last_cam_local := Vector3(0, 0, 1e9)

var terrain_material: ShaderMaterial
var ocean_material: ShaderMaterial
var atmo_material: ShaderMaterial
var cloud_material: ShaderMaterial
var _cloud_layers: Array = []      # {mi, mat, mid radius} per deck

## Surface scatter (grass/rock/boulder). Meshes+materials cached here and
## referenced by per-chunk MultiMeshes. density_scale is lowered in VR.
var scatter_density_scale: float = 1.0
var _scatter_settings: ScatterSettings
var _scatter_meshes: Array = []      # high-poly near mesh, indexed by Kind
var _scatter_meshes_far: Array = []  # low-poly far mesh, indexed by Kind
var _scatter_mats: Array = []
var _scatter_types: Array = []       # ScatterType, indexed by Kind (for detail_depth)
var _min_scatter_depth: int = 99
var _contact_mesh: ArrayMesh         # flat AO-blob quad shared by all rock contact shadows
var _contact_mat: ShaderMaterial


func _init(p_cfg: PlanetConfig = null) -> void:
	cfg = p_cfg if p_cfg != null else PlanetConfig.new()
	gen = TerrainGenerator.new(cfg, not _feature_disabled("erosion"))
	_scatter_settings = cfg.scatter if cfg.scatter != null else ScatterSettings.make_default()
	for st in _scatter_settings.types:
		if st.enabled:
			_min_scatter_depth = mini(_min_scatter_depth, st.far_depth)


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
	if cfg.is_gas_giant:
		# No heightfield terrain — just a small solid nucleus deep inside the gas.
		_make_nucleus()
	else:
		_make_terrain_material()
		if not _feature_disabled("terrain"):
			for f in range(6):
				var root := TerrainChunk.new(f, 0, 0.0, 0.0, 1.0, gen)
				_roots.append(root)
				_request(root)
	if cfg.has_ocean and not _feature_disabled("ocean"):
		_make_ocean()
	if cfg.has_atmosphere and not _feature_disabled("atmosphere"):
		_make_atmosphere()
	if cfg.has_clouds and not _feature_disabled("clouds"):
		_make_clouds()
	if cfg.has_scatter and not _feature_disabled("scatter"):
		_make_scatter_assets()
	if cfg.ring_outer > cfg.ring_inner and cfg.ring_inner > 0.0 \
			and not _feature_disabled("ring"):
		_make_ring()


func set_focus(node: Node3D) -> void:
	_focus = node
	if ring_field != null:
		ring_field.set_focus(node)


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


## Air density (drag factor): 1.0 at sea level, ~0 in space. A gas giant has no
## sea level — density is thin at the cloud-tops and thickens steeply as you
## descend, so deep gas drags you down toward the core.
func air_density_at(world_pos: Vector3) -> float:
	var dist := (world_pos - global_position).length()
	if cfg.is_gas_giant:
		if dist >= cfg.radius + cfg.atmo_height:
			return 0.0
		var deep := clampf(exp((cfg.radius - dist) / (cfg.radius * 0.22)), 0.0, 7.0)
		return deep * (1.0 - smoothstep(cfg.radius, cfg.radius + cfg.atmo_height, dist))
	var alt := dist - cfg.radius
	if alt > cfg.atmo_height:
		return 0.0
	return exp(-maxf(alt, 0.0) / cfg.rayleigh_scale_height) \
		* (1.0 - smoothstep(cfg.atmo_height * 0.75, cfg.atmo_height, alt))


## Radius of the solid surface a body would collide with. For a gas giant only
## the small nucleus is solid — the gas you fly straight through.
func collision_radius(dir_local: Vector3) -> float:
	if cfg.is_gas_giant:
		return cfg.nucleus_radius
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
		if not _scatter_meshes.is_empty() and c.depth >= _min_scatter_depth:
			params["scatter"] = true
			params["depth"] = c.depth
			params["settings"] = _scatter_settings
			params["scatter_scale"] = scatter_density_scale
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
		# Rebuild: drop stale scatter (the only children of a chunk mesh).
		for old in c.mesh_instance.get_children():
			old.queue_free()
	if result.has("scatter"):
		_attach_scatter(c.mesh_instance, result.scatter, c.depth)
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
	terrain_material.set_shader_parameter("rock_world", cfg.rocky_world)
	terrain_material.set_shader_parameter("regolith_height_tone", cfg.regolith_height_tone)
	terrain_material.set_shader_parameter("regolith_albedo", cfg.regolith_albedo)
	if not cfg.mare_map_path.is_empty() and ResourceLoader.exists(cfg.mare_map_path):
		terrain_material.set_shader_parameter("mare_map", ResourceLoader.load(cfg.mare_map_path))
		terrain_material.set_shader_parameter("mare_map_on", true)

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

	# Albedo/AO grain from the SAME noise (raw height, not a normal map): bumps
	# brighten and pits darken in lockstep with detail_normal, so the colour
	# detail reads as real relief instead of random mottling.
	var da := NoiseTexture2D.new()
	da.width = 512
	da.height = 512
	da.seamless = true
	da.noise = dnn
	terrain_material.set_shader_parameter("detail_albedo", da)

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

	var da2 := NoiseTexture2D.new()
	da2.width = 512
	da2.height = 512
	da2.seamless = true
	da2.noise = dnn2
	terrain_material.set_shader_parameter("detail_albedo2", da2)

	# Photographic surface detail (a real regolith close-up) replaces the
	# procedural grain on bodies that specify it. The SAME pair feeds both detail
	# scales — the shader reads them at ~6.5 m and ~0.9 m, so one texture covers
	# both ranges — and `detail_notile` turns on the anti-tiling warp/blend,
	# without which a photo shows an obvious repeating lattice.
	if not cfg.detail_tex_path.is_empty() and ResourceLoader.exists(cfg.detail_tex_path):
		var dtex := ResourceLoader.load(cfg.detail_tex_path)
		terrain_material.set_shader_parameter("detail_albedo", dtex)
		terrain_material.set_shader_parameter("detail_albedo2", dtex)
		terrain_material.set_shader_parameter("detail_notile", true)
		if not cfg.detail_normal_tex_path.is_empty() \
				and ResourceLoader.exists(cfg.detail_normal_tex_path):
			var ntex := ResourceLoader.load(cfg.detail_normal_tex_path)
			terrain_material.set_shader_parameter("detail_normal", ntex)
			terrain_material.set_shader_parameter("detail_normal2", ntex)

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
	# Global relief normal map (baked from the height function via
	# tools/bake_terrain_normal.gd): shades the coarse DISTANT LOD mesh with real
	# ridges instead of flat. Off (graceful) until the .res is baked + committed.
	var gn_path := "res://data/terrain_normal.res"
	if not cfg.rocky_world and ResourceLoader.exists(gn_path):
		terrain_material.set_shader_parameter("global_normal", ResourceLoader.load(gn_path))
		terrain_material.set_shader_parameter("global_normal_on", true)
	return terrain_material


## A gas giant's solid core: a small dark rocky sphere with a faint hot glow,
## deep inside the gas. Collision is the analytic nucleus_radius sphere.
func _make_nucleus() -> void:
	var sphere := SphereMesh.new()
	sphere.radius = cfg.nucleus_radius
	sphere.height = cfg.nucleus_radius * 2.0
	sphere.radial_segments = 48
	sphere.rings = 24
	var mi := MeshInstance3D.new()
	mi.name = "Nucleus"
	mi.mesh = sphere
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.16, 0.13, 0.11)
	m.roughness = 0.95
	m.emission_enabled = true
	m.emission = Color(0.45, 0.13, 0.04)
	m.emission_energy_multiplier = 0.5   # residual core heat
	mi.material_override = m
	add_child(mi)


## An equatorial asteroid ring (XZ plane): a far flat banded disc that fades
## into a streamed field of REAL asteroids you fly through (RingField).
func _make_ring() -> void:
	# Far disc: a big flat plane; the shader discards outside the annulus and
	# fades out near the camera where the asteroid instances take over.
	var disc := PlaneMesh.new()
	disc.size = Vector2(cfg.ring_outer * 2.0, cfg.ring_outer * 2.0)
	disc.subdivide_width = 12
	disc.subdivide_depth = 12
	var dmat := ShaderMaterial.new()
	dmat.shader = RING_SHADER
	dmat.set_shader_parameter("ring_inner", cfg.ring_inner)
	dmat.set_shader_parameter("ring_outer", cfg.ring_outer)
	# Wide, far hand-off: the disc only eases in past ~7 km and reaches full at
	# ~13 km, overlapping the asteroid fade-out so there's no hard seam.
	dmat.set_shader_parameter("near_fade", 13000.0)
	dmat.render_priority = 2
	var dmi := MeshInstance3D.new()
	dmi.name = "RingDisc"
	dmi.mesh = disc
	dmi.material_override = dmat
	dmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	dmi.extra_cull_margin = cfg.ring_outer   # flat mesh: keep it from culling early
	add_child(dmi)

	# Near field: streamed asteroid instances with the rock distance-fade so they
	# swell in to meet the disc hand-off (fade band ~ the RingField patch).
	var amesh := _make_rock_mesh(31, 0.5, 9, 5)
	var amat := ShaderMaterial.new()
	amat.shader = ROCK_SHADER
	# Asteroids shrink to nothing BEFORE the 11 km patch edge (no hard circle of
	# tiny rocks) and over a long band that overlaps the disc easing in.
	amat.set_shader_parameter("fade_near", 7000.0)
	amat.set_shader_parameter("fade_far", 10600.0)
	ring_field = RingField.new()
	ring_field.name = "RingField"
	add_child(ring_field)
	ring_field.setup(cfg.ring_inner, cfg.ring_outer, _focus, amesh, amat)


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
	# in-scatter on top (priority 3). See the shader headers.
	var ext := ShaderMaterial.new()
	ext.shader = ATMOSPHERE_EXT_SHADER
	ext.set_shader_parameter("planet_radius", cfg.radius)
	ext.set_shader_parameter("atmo_radius", cfg.atmo_radius)
	ext.set_shader_parameter("h_rayleigh", cfg.rayleigh_scale_height)
	ext.set_shader_parameter("h_mie", cfg.mie_scale_height)
	# Shell MESHES are 5% larger than the analytic radii the shaders march
	# against: rays missing the analytic sphere discard, so the low-poly
	# mesh silhouette (straight triangle edges!) can never clip the volume.
	_make_shell("AtmosphereExtinction", cfg.atmo_radius * 1.05, ext, 2, 96, 48)

	atmo_material = ShaderMaterial.new()
	atmo_material.shader = ATMOSPHERE_SHADER
	atmo_material.set_shader_parameter("planet_radius", cfg.radius)
	atmo_material.set_shader_parameter("atmo_radius", cfg.atmo_radius)
	atmo_material.set_shader_parameter("h_rayleigh", cfg.rayleigh_scale_height)
	atmo_material.set_shader_parameter("h_mie", cfg.mie_scale_height)
	atmo_material.set_shader_parameter("sun_intensity", cfg.sun_intensity)
	_make_shell("Atmosphere", cfg.atmo_radius * 1.05, atmo_material, 3, 96, 48)


func _make_clouds() -> void:
	var base := make_cloud_base_texture(cfg.terrain_seed)
	var detail := make_cloud_detail_texture(cfg.terrain_seed)
	# Editable CloudLayer resources from the config, or the default two-deck
	# sky (overcast + cirrus) when the config leaves it empty (.new() path).
	var layers: Array = cfg.cloud_layers
	if layers.is_empty():
		layers = CloudPresets.default_layers()
	for layer in layers:
		var cl: CloudLayer = layer
		var mat := ShaderMaterial.new()
		mat.shader = CLOUDS_SHADER
		mat.set_shader_parameter("noise_base", base)
		mat.set_shader_parameter("noise_detail", detail)
		# Gas giant: occlude the march at the nucleus (the gas fills down to it)
		# and switch the shader into banded-opaque gas mode.
		mat.set_shader_parameter("planet_radius",
			cfg.nucleus_radius if cfg.is_gas_giant else cfg.radius)
		mat.set_shader_parameter("gas_giant", cfg.is_gas_giant)
		cl.apply_to(mat, cfg.radius)
		var mi := _make_shell("Clouds_" + cl.type_name,
			(cfg.radius + cl.outer) * 1.05, mat, 1, 64, 32)
		_cloud_layers.append({
			"mi": mi, "mat": mat, "mid": cfg.radius + (cl.inner + cl.outer) * 0.5,
		})
		if cloud_material == null:
			cloud_material = mat

	# Cast the PRIMARY deck onto the ground as soft, drifting cloud shadows.
	# The terrain shader re-samples the same low-frequency cloud field toward
	# the sun (cloud_field.gdshaderinc), so the shadows track the clouds. Wind
	# and shape_freq aren't set per-layer (apply_to leaves them at the shader
	# defaults), so we pass those defaults to keep the two fields aligned.
	# Skipped on the gas giant (no heightfield terrain) and moons (no clouds).
	if terrain_material != null and cloud_material != null and not cfg.is_gas_giant:
		var shi: float = cloud_material.get_shader_parameter("shell_inner")
		var sho: float = cloud_material.get_shader_parameter("shell_outer")
		terrain_material.set_shader_parameter("cloud_shadows_on", true)
		terrain_material.set_shader_parameter("cloud_noise", base)
		terrain_material.set_shader_parameter("cloud_shell_mid", (shi + sho) * 0.5)
		terrain_material.set_shader_parameter("cloud_cov",
			cloud_material.get_shader_parameter("coverage"))
		terrain_material.set_shader_parameter("cloud_weather_strength",
			cloud_material.get_shader_parameter("weather_strength"))
		terrain_material.set_shader_parameter("cloud_shape_freq", 0.00115)
		terrain_material.set_shader_parameter("cloud_wind", Vector3(7.0, 0.0, 5.0))
		terrain_material.set_shader_parameter("cloud_shadow_strength", 0.18)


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


# ------------------------------------------------------------------ scatter

## Turn a chunk's scatter layers into one MultiMeshInstance3D per kind,
## parented to the chunk mesh so visibility/LOD/free all follow it.
func _attach_scatter(parent: MeshInstance3D, scatter: Dictionary, depth: int) -> void:
	for layer in scatter.layers:
		var kind: int = layer.kind
		var xforms: Array = layer.xforms
		var colors: PackedColorArray = layer.colors
		# Near chunks (depth >= detail_depth) get the high-poly mesh; the farther
		# (shallower) chunks carrying the same world-stable instances use the
		# low-poly mesh — so a rock refines low→high as the terrain subdivides.
		var t: ScatterType = _scatter_types[kind]
		var use_hi := t == null or depth >= t.detail_depth
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.mesh = _scatter_meshes[kind] if use_hi else _scatter_meshes_far[kind]
		mm.instance_count = xforms.size()
		for i in range(xforms.size()):
			mm.set_instance_transform(i, xforms[i])
			mm.set_instance_color(i, colors[i])
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		mmi.material_override = _scatter_mats[kind]
		# Rocks + boulders cast shadows so they're grounded; grass stays off
		# (per-blade shadows are costly and visually negligible).
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF \
			if kind == ScatterType.Kind.GRASS \
			else GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		parent.add_child(mmi)

		# Grounded contact shadow: a flat dark AO blob on the ground under each
		# near rock/boulder, so they read grounded from any sun angle (the cast
		# shadow alone is too low-contrast on dark grass). Near tier only (close
		# rocks) to keep it cheap; rocks tumble + sink, so derive the ground
		# point and surface-up (planet radial) per instance.
		if kind != ScatterType.Kind.GRASS and use_hi and _contact_mesh != null:
			var cmm := MultiMesh.new()
			cmm.transform_format = MultiMesh.TRANSFORM_3D
			cmm.mesh = _contact_mesh
			cmm.instance_count = xforms.size()
			for i in range(xforms.size()):
				var xf: Transform3D = xforms[i]
				var nrm := xf.origin.normalized()      # planet radial = surface up
				var scl := xf.basis.get_scale().x
				var surf := xf.origin + nrm * (scl * 0.25 + 0.04)  # un-sink + lift
				var rad := scl * 0.7                   # ~1.4x the rock's radius
				var tx := nrm.cross(Vector3.UP)
				if tx.length() < 0.01:
					tx = nrm.cross(Vector3.RIGHT)
				tx = tx.normalized()
				var tz := nrm.cross(tx).normalized()
				cmm.set_instance_transform(i, Transform3D(
					Basis(tx * rad, nrm, tz * rad), surf))
			var cmmi := MultiMeshInstance3D.new()
			cmmi.multimesh = cmm
			cmmi.material_override = _contact_mat
			cmmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			parent.add_child(cmmi)


## Build the cached procedural meshes + materials for each scatter kind once.
## Per-chunk MultiMeshes reference these; instances are coloured per-blade.
func _make_scatter_assets() -> void:
	_scatter_meshes.resize(3)
	_scatter_meshes_far.resize(3)
	_scatter_mats.resize(3)
	_scatter_types.resize(3)

	# Contact-shadow blob: one shared flat quad (XZ plane, +Y up); the shader
	# darkens it radially. Instanced under each near rock so they read grounded.
	var cst := SurfaceTool.new()
	cst.begin(Mesh.PRIMITIVE_TRIANGLES)
	var quad := [Vector3(-0.5, 0, -0.5), Vector3(0.5, 0, -0.5),
		Vector3(0.5, 0, 0.5), Vector3(-0.5, 0, 0.5)]
	var uvq := [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]
	for ti in [0, 1, 2, 0, 2, 3]:
		cst.set_normal(Vector3.UP)
		cst.set_uv(uvq[ti])
		cst.add_vertex(quad[ti])
	_contact_mesh = cst.commit()
	_contact_mat = ShaderMaterial.new()
	_contact_mat.shader = CONTACT_SHADER
	_contact_mat.set_shader_parameter("darkness", 0.5)

	# Two procedural detail tiers per rocky kind: a richer high-poly mesh for
	# the near tier (less blocky up close) and the old coarse mesh for the far
	# tier (cheap to carry out to the horizon). Grass is one tier.
	_scatter_meshes[ScatterType.Kind.GRASS] = _make_grass_mesh()
	_scatter_meshes_far[ScatterType.Kind.GRASS] = _scatter_meshes[ScatterType.Kind.GRASS]
	_scatter_meshes[ScatterType.Kind.ROCK] = _make_rock_mesh(11, 0.30, 12, 8)
	_scatter_meshes_far[ScatterType.Kind.ROCK] = _make_rock_mesh(11, 0.30, 6, 3)
	_scatter_meshes[ScatterType.Kind.BOULDER] = _make_rock_mesh(27, 0.42, 16, 10)
	_scatter_meshes_far[ScatterType.Kind.BOULDER] = _make_rock_mesh(27, 0.42, 7, 4)
	# Resource overrides win for both tiers (mesh_far falls back to mesh).
	for st in _scatter_settings.types:
		_scatter_types[st.kind] = st
		if st.mesh != null:
			_scatter_meshes[st.kind] = st.mesh
			_scatter_meshes_far[st.kind] = st.mesh
		if st.mesh_far != null:
			_scatter_meshes_far[st.kind] = st.mesh_far

	# Procedural rock-surface detail (normal + raw height for roughness/AO),
	# object-space triplanar in rock.gdshader so rock/boulder faces get real
	# relief and varied roughness instead of a smooth jittered blob.
	var rock_dn := NoiseTexture2D.new()
	rock_dn.width = 512
	rock_dn.height = 512
	rock_dn.seamless = true
	rock_dn.as_normal_map = true
	rock_dn.bump_strength = 8.0
	var rock_nn := FastNoiseLite.new()
	rock_nn.seed = cfg.terrain_seed + 411
	rock_nn.noise_type = FastNoiseLite.TYPE_SIMPLEX
	rock_nn.fractal_type = FastNoiseLite.FRACTAL_FBM
	rock_nn.fractal_octaves = 4
	rock_nn.frequency = 0.06
	rock_dn.noise = rock_nn
	var rock_h := NoiseTexture2D.new()
	rock_h.width = 512
	rock_h.height = 512
	rock_h.seamless = true
	rock_h.noise = rock_nn

	# One material per type. The fade band is derived from the carry (far_depth)
	# chunk's spawn distance — the distance at which that chunk first appears as
	# the terrain subdivides: spawn = 2 · split_factor · chunk_size. Fading fully
	# in by 0.7·spawn guarantees the carrying chunk is already built before the
	# instance becomes visible, so it swells in instead of popping — even at
	# speed. Scales with the body (a smaller moon fades scatter in closer).
	for st in _scatter_settings.types:
		var size_m: float = (1.0 / pow(2.0, float(st.far_depth))) * cfg.radius * 1.57
		var spawn: float = 2.0 * cfg.split_factor * size_m
		var mat := ShaderMaterial.new()
		mat.shader = GRASS_SHADER if st.kind == ScatterType.Kind.GRASS else ROCK_SHADER
		mat.set_shader_parameter("fade_near", spawn * 0.40)
		mat.set_shader_parameter("fade_far", spawn * 0.70)
		if st.kind != ScatterType.Kind.GRASS:
			mat.set_shader_parameter("rock_detail", rock_dn)
			mat.set_shader_parameter("rock_height", rock_h)
		_scatter_mats[st.kind] = mat


## A small tuft: several tapered blades (one triangle each, opaque) fanned out
## around the origin, ~1 m tall. Colour/gradient/wind come from the shader.
func _make_grass_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var rng := RandomNumberGenerator.new()
	rng.seed = 9001
	var blades := 6
	for b in range(blades):
		var ang := TAU * float(b) / float(blades) + rng.randf_range(-0.4, 0.4)
		var dir := Vector3(cos(ang), 0, sin(ang))
		var side := Vector3(-dir.z, 0, dir.x)
		var w := 0.05
		var hgt := rng.randf_range(0.8, 1.1)
		var lean := dir * rng.randf_range(0.15, 0.4)
		var base := dir * 0.04
		var apex := base + Vector3(0, hgt, 0) + lean
		st.set_uv(Vector2(0, 1)); st.add_vertex(base - side * w)
		st.set_uv(Vector2(1, 1)); st.add_vertex(base + side * w)
		st.set_uv(Vector2(0.5, 0)); st.add_vertex(apex)
	st.generate_normals()
	return st.commit()


## A lumpy rock: a sphere with per-vertex radial jitter. segs/rings set the
## tessellation so the same rock can be built at two LOD tiers (coarse far,
## fine near) — the jitter is hashed by direction so both tiers share silhouette.
static func _make_rock_mesh(seed_v: int, lumpiness: float, segs: int = 7, rings: int = 4) -> ArrayMesh:
	var sphere := SphereMesh.new()
	sphere.radius = 0.5
	sphere.height = 1.0
	sphere.radial_segments = segs
	sphere.rings = rings
	var arr := sphere.surface_get_arrays(0)
	var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	for i in range(verts.size()):
		var v := verts[i]
		var n := v.normalized()
		# Hash by rounded direction so shared verts move together (no cracks).
		var key := int((n.x + 2.0) * 97.0) * 131 + int((n.y + 2.0) * 97.0) * 17 \
			+ int((n.z + 2.0) * 97.0)
		rng.seed = seed_v * 7919 + key
		verts[i] = v + n * rng.randf_range(-lumpiness, lumpiness) * 0.5
		verts[i].y *= 0.8   # flatten slightly so they sit, not roll
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
	for i in range(idx.size()):
		st.add_vertex(verts[idx[i]])
	st.generate_normals()
	return st.commit()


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
