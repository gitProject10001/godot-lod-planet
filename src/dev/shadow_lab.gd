extends Node3D
## SHADOW LAB — isolate why scatter rocks read as "not casting shadows".
##
## A flat ground under a fully configurable sun, with a row of test casters you
## can toggle on/off (the "layers"), so you can see exactly which step breaks:
##   1 BOX            reference cube, StandardMaterial      (known-good caster)
##   2 ROCK plain     the game rock MESH + StandardMaterial (tests the shape)
##   3 ROCK game      the same rock + the real rock.gdshader (tests the shader)
##   4 ROCK multimesh the rock as a MultiMesh, like real scatter (tests that)
##   5 BOULDER        the game boulder + rock.gdshader
## Ground toggles between a neutral StandardMaterial (shadows obvious) and the
## REAL terrain.gdshader (its custom light() — shadows on dark grass, low
## contrast, which is what hides them in-game).
##
## Run:  godot --path . res://scenes/shadow_lab.tscn
## Keys: <-/-> sun azimuth   up/down sun elevation   [ / ] sun softness
##       , / . max shadow distance   M cycle ortho<->4-split   ; / ' normal_bias
##       9 / 0 shadow opacity   T shadows on/off   G ground standard<->terrain
##       Y / H ambient   1..5 toggle a caster   K print values   SPACE spin sun
##       LMB-drag orbit   wheel zoom   ESC quit
## Args: -- --lab-shots   (PNG sweep over sun angle x ground type, then quit)

const PlanetScript := preload("res://src/planet/planet.gd")
const ROCK_SHADER := preload("res://shaders/rock.gdshader")
const TERRAIN_SHADER := preload("res://shaders/terrain.gdshader")
const SHADOW_DEBUG_SHADER := preload("res://shaders/shadow_debug.gdshader")
const GROUND_NAMES := ["standard", "TERRAIN", "shadow-debug"]

var cfg := PlanetConfig.new()
var gen: TerrainGenerator
var base := Vector3.ZERO        # lab sits at planet-radius up so the terrain
                                # shader sees h~0 (flat grass), not deep ocean
var sun: DirectionalLight3D
var cam: Camera3D
var env: Environment
var label: Label
var ground: MeshInstance3D
var ground_std_mat: StandardMaterial3D
var ground_terrain_mat: ShaderMaterial
var ground_debug_mat: ShaderMaterial
var casters := {}               # name -> Node3D
var shots := false

# --- live-tunable shadow state ---
var azimuth := 35.0
var elevation := 24.0
var soft := 0.0                 # light_angular_distance (deg) — game is hard; crank up to study (TAA)
var max_dist := 2000.0          # tight = high near resolution (matches the game)
var split4 := true
var nbias := 0.1                # low: attaches at the contact; the 16384 atlas keeps it acne-free
var dbias := 0.02               # depth bias
var opacity := 1.0
var ambient := 0.18
var ground_mode := 0            # 0 standard, 1 real terrain shader, 2 shadow-debug
var spin := false

var _yaw := 0.9
var _pitch := 0.5
var _dist := 26.0
var _dragging := false


func _ready() -> void:
	shots = "--lab-shots" in OS.get_cmdline_user_args()
	base = Vector3.UP * (cfg.radius + 30.0)   # ~30 m ASL = green grass, not beach
	gen = TerrainGenerator.new(cfg, false)

	env = Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	sky.sky_material = ProceduralSkyMaterial.new()
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.6, 0.7, 0.85)
	env.ambient_light_energy = ambient
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.tonemap_exposure = 1.1
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	sun = DirectionalLight3D.new()
	sun.light_energy = 1.35
	add_child(sun)

	cam = Camera3D.new()
	cam.near = 0.1
	cam.far = 80000.0
	add_child(cam)
	cam.current = true
	# Godot's soft shadows (light_angular_distance > 0) sample stochastically and
	# stipple/dither without temporal accumulation; TAA resolves them to smooth
	# penumbrae so you can actually study softness here. (The game keeps shadows
	# near-hard, ~0.05 deg, so it stays crisp without needing TAA.)
	get_viewport().use_taa = true

	_build_ground()
	_build_casters()

	var layer := CanvasLayer.new()
	add_child(layer)
	label = Label.new()
	label.position = Vector2(16, 12)
	label.add_theme_font_size_override("font_size", 18)
	label.add_theme_color_override("font_color", Color(0.9, 1.0, 0.95))
	label.add_theme_color_override("font_outline_color", Color.BLACK)
	label.add_theme_constant_override("outline_size", 4)
	layer.add_child(label)

	_apply_shadow()
	_update_label()
	if shots:
		_do_shots()


func _build_ground() -> void:
	# Build the ground as a flat grid whose VERTICES already sit at planet
	# radius (+Y), NOT a PlaneMesh at local origin. The terrain shader reads
	# v_lpos = VERTEX as a planet-CENTRED position; a plane at the origin makes
	# its "up" horizontal -> garbage shading that hid the shadows. With vertices
	# at y=radius the shader sees flat, sea-level ground, exactly like the game.
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var cells := 24
	var half := 60.0
	var y := base.y
	for j in range(cells):
		for i in range(cells):
			var x0 := -half + 2.0 * half * float(i) / float(cells)
			var x1 := -half + 2.0 * half * float(i + 1) / float(cells)
			var z0 := -half + 2.0 * half * float(j) / float(cells)
			var z1 := -half + 2.0 * half * float(j + 1) / float(cells)
			for v in [Vector3(x0, y, z0), Vector3(x1, y, z0), Vector3(x1, y, z1),
					Vector3(x0, y, z0), Vector3(x1, y, z1), Vector3(x0, y, z1)]:
				st.set_normal(Vector3.UP)
				st.set_uv(Vector2((v.x + half) / (2.0 * half), (v.z + half) / (2.0 * half)))
				st.add_vertex(v)
	ground = MeshInstance3D.new()
	ground.mesh = st.commit()
	ground.position = Vector3.ZERO        # vertices are already at planet radius
	ground.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(ground)

	ground_std_mat = StandardMaterial3D.new()
	ground_std_mat.albedo_color = Color(0.62, 0.62, 0.64)
	ground_std_mat.roughness = 0.95

	# The REAL terrain material: at y=planet_radius the plane reads as flat,
	# sea-level grass, so its custom light()/ambient is exactly what the game
	# ground uses — the honest test of the receiver.
	ground_terrain_mat = PlanetScript.build_terrain_material(cfg, gen)
	# The flat patch sits at the pole (lat~1); push the snow line out of reach so
	# it renders as the green grass biome — the dark surface where the user's
	# rock shadows actually wash out.
	ground_terrain_mat.set_shader_parameter("snow_base", 9000.0)
	ground_debug_mat = ShaderMaterial.new()
	ground_debug_mat.shader = SHADOW_DEBUG_SHADER
	_set_ground_material()


func _set_ground_material() -> void:
	match ground_mode:
		1: ground.material_override = ground_terrain_mat
		2: ground.material_override = ground_debug_mat
		_: ground.material_override = ground_std_mat


## A rock material exactly like the game's (rock.gdshader) but with a far fade
## band so the test rocks stay full-size at lab range. cam_world is fed each
## frame in _process, same as main does, so the fade behaves like the game.
func _rock_material() -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = ROCK_SHADER
	m.set_shader_parameter("fade_near", 200.0)
	m.set_shader_parameter("fade_far", 400.0)
	return m


func _add_caster(key: String, node: Node3D, x: float, lift: float) -> void:
	node.position = base + Vector3(x, lift, 0.0)
	add_child(node)
	casters[key] = node


func _build_casters() -> void:
	var grey := StandardMaterial3D.new()
	grey.albedo_color = Color(0.72, 0.72, 0.74)
	grey.roughness = 0.9

	# 1 — reference box
	var box := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(1.6, 1.6, 1.6)
	box.mesh = bm
	box.material_override = grey
	_add_caster("box", box, -10.0, 0.8)

	var rock_mesh := PlanetScript._make_rock_mesh(11, 0.30, 12, 8)
	var boulder_mesh := PlanetScript._make_rock_mesh(27, 0.42, 16, 10)

	# 2 — rock mesh, plain StandardMaterial (isolates the shape)
	var rp := MeshInstance3D.new()
	rp.mesh = rock_mesh
	rp.material_override = grey
	rp.scale = Vector3.ONE * 1.8
	_add_caster("rock_plain", rp, -5.0, 0.5)

	# 3 — rock mesh, the REAL rock.gdshader (isolates the shader)
	var rg := MeshInstance3D.new()
	rg.mesh = rock_mesh
	rg.material_override = _rock_material()
	rg.scale = Vector3.ONE * 1.8
	_add_caster("rock_game", rg, 0.0, 0.5)

	# 4 — rock as a MultiMesh, exactly like the in-game scatter
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = rock_mesh
	mm.instance_count = 5
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for i in range(5):
		var off := Vector3(rng.randf_range(-1.4, 1.4), 0.0, rng.randf_range(-1.4, 1.4))
		var s := rng.randf_range(1.0, 1.8)
		mm.set_instance_transform(i, Transform3D(Basis().scaled(Vector3.ONE * s), off))
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = _rock_material()
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	_add_caster("rock_mm", mmi, 5.0, 0.4)

	# 5 — boulder, rock.gdshader
	var bo := MeshInstance3D.new()
	bo.mesh = boulder_mesh
	bo.material_override = _rock_material()
	bo.scale = Vector3.ONE * 2.6
	_add_caster("boulder", bo, 11.0, 0.7)


func _apply_shadow() -> void:
	var el := deg_to_rad(elevation)
	var az := deg_to_rad(azimuth)
	var to_sun := Vector3(cos(el) * cos(az), sin(el), cos(el) * sin(az)).normalized()
	sun.global_transform = Transform3D(
		Basis.looking_at(-to_sun, Vector3.UP).orthonormalized(), base + Vector3.UP * 40.0)
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS \
		if split4 else DirectionalLight3D.SHADOW_ORTHOGONAL
	sun.directional_shadow_max_distance = max_dist
	sun.directional_shadow_blend_splits = split4
	sun.light_angular_distance = soft
	sun.shadow_normal_bias = nbias
	sun.shadow_bias = dbias
	sun.shadow_opacity = opacity
	sun.visible = true
	env.ambient_light_energy = ambient
	for key in casters:
		(casters[key] as Node3D).visible = true


func _update_label() -> void:
	var shown := []
	for key in casters:
		if (casters[key] as Node3D).visible:
			shown.append(key)
	label.text = "SHADOW LAB   ground=%s [G]   shadows=%s\n" % [
			GROUND_NAMES[ground_mode],
			"on" if sun.shadow_enabled else "OFF"] \
		+ "sun  azim %.0f [<-/->]   elev %.0f [up/dn]   soft %.2f deg [ [ / ] ]%s\n" % [
			azimuth, elevation, soft, "   (spinning)" if spin else ""] \
		+ "shadow  max_dist %.0f [, .]   mode %s [M]   normal_bias %.2f [; ']   opacity %.2f [9 0]\n" % [
			max_dist, "4-split" if split4 else "ortho", nbias, opacity] \
		+ "ambient %.2f [Y/H]   casters: %s\n" % [ambient, ", ".join(shown)] \
		+ "[1]box [2]rock-plain [3]rock-shader [4]rock-multimesh [5]boulder   [T]shadow [G]ground [SPACE]spin [K]print"


func _process(dt: float) -> void:
	if spin:
		azimuth = fmod(azimuth + dt * 18.0, 360.0)
	_apply_shadow()
	# Feed the globals the rock/terrain shaders read (same as main does).
	RenderingServer.global_shader_parameter_set("sun_dir", sun.global_transform.basis.z)
	RenderingServer.global_shader_parameter_set("sun_energy", 1.0)
	RenderingServer.global_shader_parameter_set("cam_world", cam.global_position)
	var off := Vector3(cos(_pitch) * cos(_yaw), sin(_pitch), cos(_pitch) * sin(_yaw)) * _dist
	cam.global_transform = Transform3D(
		Basis.looking_at(-off, Vector3.UP).orthonormalized(), base + off)
	if spin:
		_update_label()


func _do_shots() -> void:
	for gm in [0, 1, 2]:
		ground_mode = gm
		_set_ground_material()
		for el in [12.0, 30.0]:
			elevation = el
			_apply_shadow()
			for _k in range(28):     # let TAA converge before the grab
				await get_tree().process_frame
			await RenderingServer.frame_post_draw
			var img := get_viewport().get_texture().get_image()
			var nm: String = ["std", "terrain", "dbg"][gm]
			img.save_png(ProjectSettings.globalize_path(
				"res://dev_shots/shadowlab_%s_el%02d.png" % [nm, int(el)]))
			print("[shadowlab] saved %s el=%.0f" % [nm, el])
	get_tree().quit()


func _toggle(key: String) -> void:
	if casters.has(key):
		var n := casters[key] as Node3D
		n.visible = not n.visible
	_update_label()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT:
			_dragging = event.pressed
		elif event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
			_dist = maxf(_dist / 1.12, 4.0)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
			_dist = minf(_dist * 1.12, 4000.0)
	elif event is InputEventMouseMotion and _dragging:
		_yaw += event.relative.x * 0.005
		_pitch = clampf(_pitch - event.relative.y * 0.005, -1.4, 1.4)
	elif event is InputEventKey and event.pressed:
		match event.keycode:
			KEY_LEFT: azimuth = fmod(azimuth - 6.0 + 360.0, 360.0)
			KEY_RIGHT: azimuth = fmod(azimuth + 6.0, 360.0)
			KEY_UP: elevation = clampf(elevation + 3.0, -5.0, 90.0)
			KEY_DOWN: elevation = clampf(elevation - 3.0, -5.0, 90.0)
			KEY_BRACKETLEFT: soft = maxf(soft - 0.05, 0.0)
			KEY_BRACKETRIGHT: soft = minf(soft + 0.05, 5.0)
			KEY_COMMA: max_dist = maxf(max_dist - 500.0, 200.0)
			KEY_PERIOD: max_dist = minf(max_dist + 500.0, 20000.0)
			KEY_M: split4 = not split4
			KEY_SEMICOLON: nbias = maxf(nbias - 0.25, 0.0)
			KEY_APOSTROPHE: nbias = minf(nbias + 0.25, 6.0)
			KEY_9: opacity = maxf(opacity - 0.1, 0.0)
			KEY_0: opacity = minf(opacity + 0.1, 1.0)
			KEY_T: sun.shadow_enabled = not sun.shadow_enabled
			KEY_G:
				ground_mode = (ground_mode + 1) % 3
				_set_ground_material()
			KEY_Y: ambient = minf(ambient + 0.04, 1.0)
			KEY_H: ambient = maxf(ambient - 0.04, 0.0)
			KEY_1: _toggle("box")
			KEY_2: _toggle("rock_plain")
			KEY_3: _toggle("rock_game")
			KEY_4: _toggle("rock_mm")
			KEY_5: _toggle("boulder")
			KEY_SPACE: spin = not spin
			KEY_K: _print_values()
			KEY_ESCAPE: get_tree().quit()
		_update_label()


func _print_values() -> void:
	print("[shadowlab] azim=%.0f elev=%.0f soft=%.2f max_dist=%.0f mode=%s nbias=%.2f opacity=%.2f ambient=%.2f ground=%s" % [
		azimuth, elevation, soft, max_dist, "4split" if split4 else "ortho",
		nbias, opacity, ambient, GROUND_NAMES[ground_mode]])
