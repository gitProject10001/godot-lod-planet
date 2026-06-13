extends Node3D
## Cloud LAB: author cloud types in isolation, then ship the numbers via
## CloudPresets / PlanetConfig.cloud_layers. One full shell per preset,
## no terrain, live parameter editing.
##
## Run:   godot --path . res://scenes/cloud_lab.tscn
## Keys:  1-5 select type (cumulus, stratocumulus, stratus, altocumulus,
##        cirrus) — Q/A coverage  W/S density  E/D detail  R/F streak
##        T/G cell clustering — C print current values to console —
##        LMB-drag look around, wheel = altitude (fly through the deck!)
## Args:  -- --lab-shots  (one PNG per preset from a mid vantage, then quit)

var cfg := PlanetConfig.new()
var mat: ShaderMaterial
var mi: MeshInstance3D
var sun: DirectionalLight3D
var cam: Camera3D
var label: Label
var shots := false

var type_idx := 0
var params := {}
var alt := 300.0
var _yaw := 0.0
var _pitch := 0.12
var _dragging := false

@onready var up := Vector3.UP


func _ready() -> void:
	shots = "--lab-shots" in OS.get_cmdline_user_args()

	sun = DirectionalLight3D.new()
	add_child(sun)
	var to_sun := (up * 0.45 + Vector3(1, 0, 0) * 0.89).normalized()
	sun.global_transform.basis = Basis.looking_at(-to_sun, Vector3.BACK).orthonormalized()
	sun.light_energy = 1.3

	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	sky.sky_material = ProceduralSkyMaterial.new()
	env.sky = sky
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.tonemap_exposure = 1.2
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	cam = Camera3D.new()
	cam.near = 0.5
	cam.far = 60000.0
	add_child(cam)
	cam.current = true

	var layer := CanvasLayer.new()
	add_child(layer)
	label = Label.new()
	label.position = Vector2(18, 12)
	label.add_theme_font_size_override("font_size", 20)
	label.add_theme_color_override("font_color", Color(0.85, 1.0, 0.92))
	layer.add_child(label)

	mat = ShaderMaterial.new()
	mat.shader = preload("res://shaders/clouds.gdshader")
	mat.set_shader_parameter("noise_base", Planet.make_cloud_base_texture(cfg.terrain_seed))
	mat.set_shader_parameter("noise_detail", Planet.make_cloud_detail_texture(cfg.terrain_seed))
	mat.set_shader_parameter("planet_radius", cfg.radius)
	_apply_type(0)

	if shots:
		_do_shots()


func _apply_type(i: int) -> void:
	type_idx = wrapi(i, 0, CloudPresets.ORDER.size())
	var tname: String = CloudPresets.ORDER[type_idx]
	params = CloudPresets.get_preset(tname)
	CloudPresets.apply(mat, tname, cfg.radius)
	# (Re)build the shell mesh at this type's outer radius.
	if mi != null:
		mi.queue_free()
	var sphere := SphereMesh.new()
	var r: float = (cfg.radius + params.outer) * 1.05
	sphere.radius = r
	sphere.height = r * 2.0
	sphere.radial_segments = 64
	sphere.rings = 32
	mi = MeshInstance3D.new()
	mi.mesh = sphere
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.position = -up * cfg.radius
	add_child(mi)
	alt = clampf(alt, 50.0, params.outer + 2000.0)
	_update_label()


func _tweak(key: String, delta: float, lo: float, hi: float) -> void:
	params[key] = clampf(params[key] + delta, lo, hi)
	mat.set_shader_parameter(key, params[key])
	_update_label()


func _update_label() -> void:
	label.text = "CLOUD LAB — %d/%d  %s   (alt %.0f m, band %.0f-%.0f)\n" \
		% [type_idx + 1, CloudPresets.ORDER.size(),
		CloudPresets.ORDER[type_idx].to_upper(), alt, params.inner, params.outer] \
		+ "coverage %.2f [Q/A]   density %.4f [W/S]   detail %.2f [E/D]   streak %.1f [R/F]   cells %.2f [T/G]\n" \
		% [params.coverage, params.density_scale, params.detail_strength,
		params.streak, params.cell_strength] \
		+ "[1-5] type   [C] save .tres   wheel = altitude   LMB-drag = look"


## [C] print the dials AND save them as an editable CloudLayer .tres you can
## drop into PlanetConfig.cloud_layers.
func _print_preset() -> void:
	var tname: String = CloudPresets.ORDER[type_idx]
	print("\"%s\": %s" % [tname, JSON.stringify(params)])
	var cl := CloudLayer.new()
	cl.type_name = tname
	cl.inner = params.inner
	cl.outer = params.outer
	cl.coverage = params.coverage
	cl.density_scale = params.density_scale
	cl.cell_freq = params.cell_freq
	cl.weather_strength = params.weather_strength
	cl.cell_strength = params.cell_strength
	cl.detail_strength = params.detail_strength
	cl.streak = params.streak
	cl.profile = params.profile
	cl.light_absorb = params.light_absorb
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://data/clouds"))
	var path := "res://data/clouds/%s_custom.tres" % tname
	ResourceSaver.save(cl, path)
	print("[cloudlab] saved ", path)


func _process(_dt: float) -> void:
	RenderingServer.global_shader_parameter_set("sun_dir", sun.global_transform.basis.z)
	RenderingServer.global_shader_parameter_set("sun_energy", 1.0)
	var fwd := (Vector3(cos(_yaw), 0, sin(_yaw)) * cos(_pitch) + up * sin(_pitch)).normalized()
	cam.global_transform = Transform3D(
		Basis.looking_at(fwd, up).orthonormalized(), up * alt)


func _do_shots() -> void:
	for i in range(CloudPresets.ORDER.size()):
		_apply_type(i)
		alt = params.inner * 0.45      # below the deck, looking up at it
		_pitch = 0.35
		for _k in range(10):
			await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var img := get_viewport().get_texture().get_image()
		img.save_png(ProjectSettings.globalize_path(
			"res://dev_shots/cloudlab_%s.png" % CloudPresets.ORDER[type_idx]))
		print("[cloudlab] saved ", CloudPresets.ORDER[type_idx])
	get_tree().quit()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT:
			_dragging = event.pressed
		elif event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
			alt = minf(alt * 1.12, params.outer + 3000.0)
			_update_label()
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
			alt = maxf(alt / 1.12, 40.0)
			_update_label()
	elif event is InputEventMouseMotion and _dragging:
		_yaw += event.relative.x * 0.004
		_pitch = clampf(_pitch - event.relative.y * 0.004, -0.9, 1.4)
	elif event is InputEventKey and event.pressed:
		match event.keycode:
			KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6:
				_apply_type(event.keycode - KEY_1)
			KEY_Q: _tweak("coverage", 0.04, 0.05, 1.0)
			KEY_A: _tweak("coverage", -0.04, 0.05, 1.0)
			KEY_W: _tweak("density_scale", 0.002, 0.001, 0.06)
			KEY_S: _tweak("density_scale", -0.002, 0.001, 0.06)
			KEY_E: _tweak("detail_strength", 0.1, 0.0, 2.0)
			KEY_D: _tweak("detail_strength", -0.1, 0.0, 2.0)
			KEY_R: _tweak("streak", 0.5, 1.0, 16.0)
			KEY_F: _tweak("streak", -0.5, 1.0, 16.0)
			KEY_T: _tweak("cell_strength", 0.1, 0.0, 1.0)
			KEY_G: _tweak("cell_strength", -0.1, 0.0, 1.0)
			KEY_C: _print_preset()
			KEY_ESCAPE: get_tree().quit()
