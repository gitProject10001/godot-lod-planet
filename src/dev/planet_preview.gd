@tool
extends Node3D
## Editor-only world preview: the game builds everything in code at runtime,
## so without this the edited scene is an empty viewport. In the editor this
## node spawns the real Planet (terrain LOD streams around the editor
## camera), a sun and an environment. At runtime it deletes itself — the
## game's main.gd builds its own world exactly as before.

## Assign the same default_planet.tres the game uses so the editor preview is
## WYSIWYG. Tweak it (or its noise / cloud sub-resources) and press Rebuild.
@export var planet_config: PlanetConfig
@export_tool_button("Rebuild preview") var _rebuild_action = _rebuild

var _sun: DirectionalLight3D


func _ready() -> void:
	if not Engine.is_editor_hint():
		queue_free()
		return
	if get_child_count() > 0:
		return  # already built (script reload)
	_build()


## Free and rebuild the preview from the current config (Inspector button).
func _rebuild() -> void:
	if not Engine.is_editor_hint():
		return
	for c in get_children():
		c.queue_free()
	_sun = null
	await get_tree().process_frame
	_build()


func _build() -> void:
	var planet := Planet.new(planet_config)
	planet.name = "PreviewPlanet"

	# Pick a scenic surface point and OFFSET the whole planet so that point
	# sits at the world origin — the editor camera starts at the origin, and
	# the planet is 6 km in radius, so without this the camera is buried at
	# the planet's core (looking at back-face-culled terrain = nothing). This
	# mirrors what the floating-origin system does at runtime.
	var c := Vector3.UP
	if planet.gen.patch != null:
		c = planet.gen.patch.center
	else:
		c = planet.gen.find_spawn_site()
	var surf_h := planet.gen.height_at(c)
	planet.position = -c * (planet.cfg.radius + surf_h)
	add_child(planet)

	# Terrain chunks only turn visible once the planet has a LOD focus. Give
	# it a fixed focus at the origin (the spawn surface) so the local patch
	# builds in full detail immediately; planet.gd upgrades this to the live
	# editor camera when it can read one, so LOD follows your navigation.
	var focus := Marker3D.new()
	focus.name = "PreviewFocus"
	add_child(focus)
	planet.set_focus(focus)

	_sun = DirectionalLight3D.new()
	_sun.light_energy = 1.35
	_sun.shadow_enabled = true
	_sun.directional_shadow_max_distance = 2600.0
	add_child(_sun)
	var east := c.cross(Vector3.UP)
	if east.length_squared() < 0.01:
		east = Vector3.RIGHT
	east = east.normalized()
	var to_sun := (c * 0.55 + east * 0.84).normalized()
	var up_ref := Vector3.UP if absf(to_sun.dot(Vector3.UP)) < 0.95 else Vector3.RIGHT
	_sun.global_transform.basis = Basis.looking_at(-to_sun, up_ref).orthonormalized()

	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	var mat := ShaderMaterial.new()
	mat.shader = preload("res://shaders/starfield.gdshader")
	sky.sky_material = mat
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.55, 0.65, 0.8)
	env.ambient_light_energy = 0.12
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.tonemap_exposure = 1.25
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)


func _process(_dt: float) -> void:
	if not Engine.is_editor_hint():
		return
	# The editor 3D camera defaults to a 4 km far plane; the planet is 6 km
	# in radius with sky shells beyond, so distant terrain/atmosphere get
	# clipped and the starfield shows through as a black band (same class as
	# the VR far-plane bug). Push every editor viewport camera's far out.
	if Engine.has_singleton("EditorInterface"):
		var ei = Engine.get_singleton("EditorInterface")
		for i in range(4):
			var vp = ei.get_editor_viewport_3d(i)
			var ec: Camera3D = vp.get_camera_3d() if vp != null else null
			if ec != null and ec.far < 80000.0:
				ec.far = 90000.0
				ec.near = 0.1
	if _sun != null:
		RenderingServer.global_shader_parameter_set(
			"sun_dir", _sun.global_transform.basis.z)
		RenderingServer.global_shader_parameter_set("sun_energy", 1.0)
