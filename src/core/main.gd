extends Node3D
## World assembly: builds the universe tree, places the player on a scenic
## coastal spot, scatters combat drones, parks the objective beacon in orbit
## and wires the floating-origin system. Also drives the sun and the global
## shader parameters, and configures dev-probe verification scenarios.
##
## Scene tree:
##   Main
##   ├── Sun (DirectionalLight3D)         — orientation only, never shifted
##   ├── WorldEnvironment                 — starfield sky, tonemap, glow
##   ├── Universe (Node3D)                — everything the origin rebase moves
##   │   ├── Planet  ├── Ship  ├── ShipCamera  ├── ProjectilePool
##   │   ├── Drone xN  └── Beacon
##   └── CanvasLayer/HUD

const STARFIELD := preload("res://shaders/starfield.gdshader")
const RELATIVITY_POST := preload("res://shaders/relativity_post.gdshader")
const VIGNETTE := preload("res://shaders/vignette.gdshader")
const DEFAULT_CONFIG := "res://data/default_planet.tres"
const SUN_DISTANCE := 1400000.0   # the star is a real body, ~1.4 Mm away
const SUN_RADIUS := 105000.0      # ~4.3° disc from the planet
const FOG_MAX := 0.34             # max aerial-perspective haze at the far distance (sea level)

## Edit this in the Inspector (or leave null to load default_planet.tres) to
## drive the whole planet from a saved asset.
@export var planet_config: PlanetConfig

var universe: Node3D
var planet: Planet
var ship: Ship
var cam: ShipCamera
var pool: ProjectilePool
var sun: DirectionalLight3D
var dock_zone: DockZone = null         # hub: dock for contracts + upgrades
var _survey_poi: SurveyPOI = null      # current survey objective (if any)
var origin: FloatingOrigin
var pilot: Pilot = null
var hud_node: HUD = null
var drones: Array = []
var vr_active := false
var env_ref: Environment
var capital_ship: Node3D = null
var moon: Planet = null
var moon2: Planet = null
var gas_giant: Planet = null
var sun_body: MeshInstance3D = null
var _god_rays: GodRaysEffect = null   # screen-space crepuscular rays (compositor)

var _spawn_dir := Vector3.UP
var _sun_rotates := true
var _tint_patch := false
var _rel_rect: ColorRect = null   # relativistic post, shown only while warping


## Assigned config, else the shipped default asset, else code defaults.
func _resolve_config() -> PlanetConfig:
	if planet_config != null:
		return planet_config
	if ResourceLoader.exists(DEFAULT_CONFIG):
		return ResourceLoader.load(DEFAULT_CONFIG)
	return null  # Planet._init falls back to PlanetConfig.new()


func _ready() -> void:
	print("[boot] main ready")
	universe = Node3D.new()
	universe.name = "Universe"
	add_child(universe)

	planet = Planet.new(_resolve_config())
	planet.name = "Planet"
	universe.add_child(planet)
	print("[boot] planet added")

	# The erosion bake is centred on the spawn site; once baked, the patch
	# itself defines the site so the two can never drift apart.
	if planet.gen.patch != null:
		_spawn_dir = planet.gen.patch.center
	else:
		_spawn_dir = planet.gen.find_spawn_site()
	print("[boot] spawn site: ", _spawn_dir, "  erosion patch: ", planet.gen.patch != null)
	_setup_sun()
	_setup_environment()

	ship = Ship.new()
	ship.name = "Ship"
	ship.planet = planet
	universe.add_child(ship)
	_place_ship_at_spawn()

	cam = ShipCamera.new()
	cam.name = "ShipCamera"
	cam.target = ship
	universe.add_child(cam)
	cam.snap()
	ship.camera = cam
	planet.set_focus(cam)

	pool = ProjectilePool.new()
	pool.name = "Bolts"
	pool.planet = planet
	pool.ship = ship
	pool.get_drones = func() -> Array: return drones
	universe.add_child(pool)
	ship.pool = pool
	ship.damaged.connect(func(_a): cam.kick(0.8))
	ship.fired.connect(func(): cam.kick(0.06))

	_spawn_capital_ship()
	_spawn_dock()                 # hub at the capital ship (sets ship.beacon_ref)
	_spawn_moon()
	_spawn_moon2()
	_spawn_gas_giant()
	var grav_bodies: Array = [planet]
	if moon != null:
		grav_bodies.append(moon)
	if moon2 != null:
		grav_bodies.append(moon2)
	if gas_giant != null:
		grav_bodies.append(gas_giant)
	ship.bodies = grav_bodies

	_try_init_vr()
	_setup_relativity_post()

	origin = FloatingOrigin.new()
	origin.name = "FloatingOrigin"
	add_child(origin)
	origin.setup(ship, universe)
	origin.origin_shifted.connect(pool.on_origin_shift)

	if not DevProbe.is_disabled("hud"):
		hud_node = HUD.new()
		hud_node.ship = ship
		hud_node.planet = planet
		hud_node.drones_getter = func() -> Array: return drones
		hud_node.objective_getter = func() -> Dictionary: return objective_info()
		if vr_active:
			# In XR a CanvasLayer is invisible: render the same HUD into a
			# SubViewport shown on a panel above the cockpit dash.
			var sv := SubViewport.new()
			sv.size = Vector2i(1024, 512)
			sv.transparent_bg = true
			sv.render_target_update_mode = SubViewport.UPDATE_ALWAYS
			add_child(sv)
			sv.add_child(hud_node)
			ship.attach_hud_panel(sv.get_texture())
		else:
			var layer := CanvasLayer.new()
			add_child(layer)
			layer.add_child(hud_node)

	ship.apply_upgrades(GameState.upgrades)
	GameState.active_changed.connect(_on_active_changed)
	print("[boot] world assembled — frontier loop ready")

	if DevProbe.is_disabled("shipsim"):
		ship.frozen = true
	if DevProbe.active:
		_setup_probe(DevProbe.probe_name)
	else:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _process(dt: float) -> void:
	if _sun_rotates and not DevProbe.active:
		sun.rotate(Vector3.UP, dt * TAU / 2400.0)   # 40-minute day
	var sd := sun.global_transform.basis.z
	RenderingServer.global_shader_parameter_set("sun_dir", sd)
	RenderingServer.global_shader_parameter_set("sun_energy", 1.0)
	# Real camera position for distance-based effects (scatter LOD fade): during
	# the shadow pass CAMERA_POSITION_WORLD is the light's camera, not the
	# player's, so reading it there collapses faded rocks → they cast no shadow.
	# Feeding the true camera position via a global keeps the fade correct in
	# every pass, so near rocks stay full-size and DO cast shadows.
	var acam := get_viewport().get_camera_3d()
	if acam != null:
		RenderingServer.global_shader_parameter_set("cam_world", acam.global_position)
		_update_god_rays(acam, sd)
	# Keep the star body parked far out along the light direction (tracks
	# the day cycle and the floating origin via planet.global_position).
	if sun_body != null and planet != null:
		sun_body.global_position = planet.global_position + sd * SUN_DISTANCE

	# Aerial-perspective haze tied to air density: present at the surface, fading
	# with altitude to ZERO in space (and hazing inside the gas giant). In DEPTH
	# mode fog_density is the max-opacity scale, so this caps how thick the far
	# distance can get; the near field stays crisp via fog_depth_begin.
	if env_ref != null and ship != null and ship.planet != null:
		var air := ship.planet.air_density_at(ship.global_position)
		env_ref.fog_density = 0.0 if DevProbe.is_disabled("fog") \
			else FOG_MAX * clampf(air, 0.0, 1.0)

	_update_relativity(ship.warp_beta if ship != null else 0.0)


## Feed the relativistic-visual globals (apparent β, world heading, and the
## heading's screen position) read by the starfield shader + the post layer.
## β is halved in VR for comfort. DevProbe.force_warp lets a headless probe
## drive the effect without a human holding G.
func _update_relativity(p_beta: float) -> void:
	var beta := p_beta
	var rdir := Vector3(0, 0, 1)
	if ship != null and ship.velocity.length() > 1.0:
		rdir = ship.velocity.normalized()
	if DevProbe.force_warp > 0.0:
		beta = DevProbe.force_warp
		rdir = DevProbe.force_warp_dir
	if vr_active:
		beta *= 0.4
	var rscreen := Vector2(0.5, 0.5)
	var c3d := get_viewport().get_camera_3d()
	if c3d != null and beta > 0.001:
		var ahead := c3d.global_position + rdir * 1000.0
		if not c3d.is_position_behind(ahead):
			var vs := get_viewport().get_visible_rect().size
			if vs.x > 0.0 and vs.y > 0.0:
				rscreen = c3d.unproject_position(ahead) / vs
	RenderingServer.global_shader_parameter_set("rel_beta", beta)
	RenderingServer.global_shader_parameter_set("rel_dir", rdir)
	RenderingServer.global_shader_parameter_set("rel_screen", rscreen)
	if _rel_rect != null:
		# Post off entirely in normal flight (and via --disable=relpost).
		_rel_rect.visible = beta > 0.001 and not DevProbe.is_disabled("relpost")


## Feed the god-rays compositor the sun's screen position and whether it faces
## the camera. We project the ACTUAL star body position (planet-relative, like
## _make_sun_body) rather than the sun direction from the camera — the camera
## sits a whole planet-radius off the planet centre, so a direction-only
## projection would parallax-shift the glow off the real sun disc (a "second
## sun"). When the sun is behind the camera dir_sign goes negative → shader off.
func _update_god_rays(cam3d: Camera3D, sd: Vector3) -> void:
	if _god_rays == null or planet == null:
		return
	var sun_world := planet.global_position + sd * SUN_DISTANCE
	var to_sun := (sun_world - cam3d.global_position).normalized()
	var fwd := -cam3d.global_transform.basis.z
	_god_rays.dir_sign = fwd.dot(to_sun)
	if _god_rays.dir_sign > 0.0 and not cam3d.is_position_behind(sun_world):
		var vs := get_viewport().get_visible_rect().size
		if vs.x > 0.0 and vs.y > 0.0:
			_god_rays.sun_uv = cam3d.unproject_position(sun_world) / vs


func _input(event: InputEvent) -> void:
	if DevProbe.active:
		return
	if event is InputEventKey and event.pressed:
		if event.keycode == KEY_ESCAPE:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		elif event.keycode == KEY_T:
			ship.assist = not ship.assist
		elif event.keycode == KEY_Y:
			ship.invert_pitch = not ship.invert_pitch
		elif event.keycode == KEY_V and pilot == null and not vr_active:
			ship.set_cockpit_mode(not ship.cockpit_mode)
		elif event.keycode == KEY_M:
			ship.toggle_hologram()
		elif event.keycode == KEY_P:
			# Debug: tint the erosion patch magenta to correlate artifacts.
			_tint_patch = not _tint_patch
			planet.terrain_material.set_shader_parameter("patch_tint", _tint_patch)
		elif event.keycode == KEY_F:
			_toggle_pilot()
		elif GameState.docked:
			# Contract board (while docked): 1/2/3 accept offers, 4-7 buy upgrades.
			match event.keycode:
				KEY_1: _accept_offer(0)
				KEY_2: _accept_offer(1)
				KEY_3: _accept_offer(2)
				KEY_4: _buy("weapon")
				KEY_5: _buy("shield")
				KEY_6: _buy("drive")
				KEY_7: _buy("scan")
	elif event is InputEventMouseButton and event.pressed \
			and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


# ------------------------------------------------------------------- VR

## PCVR via OpenXR (Quest 3 over Link/Air Link/Steam Link). Head-look in
## the cockpit; the ship is flown exactly as in flat mode. OPT-IN: flat is the
## default, pass `--vr` to enter the headset. (OpenXR's boot-time startup alert
## is suppressed via project.godot, so a normal flat launch shows no popup.)
func _try_init_vr() -> void:
	if DevProbe.active or not ("--vr" in OS.get_cmdline_user_args()):
		return
	var xr := XRServer.find_interface("OpenXR")
	if xr == null or not xr.is_initialized() and not xr.initialize():
		print("[vr] OpenXR not available — running flat")
		return
	vr_active = true
	get_viewport().use_xr = true
	var rig := VRRig.new()
	rig.name = "VRRig"
	rig.ship = ship
	universe.add_child(rig)
	ship.set_cockpit_mode(true)
	cam.current = false
	planet.set_focus(rig.xr_camera)
	# 72 Hz stereo preset: SSAO off, one cloud deck, LOD depth 9 (scatter still
	# carries — every far_depth ≤ 9), thinner scatter via density_scale, no
	# MSAA, slight render-scale headroom.
	env_ref.ssao_enabled = false
	planet.cfg.max_lod_depth = 9
	planet.cfg.split_factor = 2.6      # keep the flat LOD push-out (3.4) off the VR budget
	planet.scatter_density_scale = 0.4
	get_viewport().msaa_3d = Viewport.MSAA_DISABLED
	get_viewport().scaling_3d_scale = 0.9
	if planet._cloud_layers.size() > 1:
		(planet._cloud_layers[1].mi as MeshInstance3D).visible = false
	print("[vr] OpenXR initialised — VR cockpit active")


# ------------------------------------------------------------ pilot mode

## F: step out of the parked ship / board it again. The pilot becomes the
## floating-origin focus and the planet's LOD focus while on foot.
func _toggle_pilot() -> void:
	if vr_active:
		return  # v1: VR is cockpit-only; walking stays a flat-screen mode
	if pilot == null:
		if ship.velocity.length() > 4.0 \
				or planet.altitude_above_terrain(ship.global_position) > 6.0:
			return  # must be parked on the ground
		ship.controls_enabled = false
		ship.velocity = Vector3.ZERO
		pilot = Pilot.new()
		pilot.name = "Pilot"
		pilot.planet = planet
		universe.add_child(pilot)
		var spot := ship.global_position + ship.global_transform.basis.x * 5.0
		var sdir := (spot - planet.global_position).normalized()
		var h := maxf(planet.gen.height_at(sdir), -1.2)
		pilot.activate(
			planet.global_position + sdir * (planet.cfg.radius + h + Pilot.EYE),
			-ship.global_transform.basis.z)
		origin.focus = pilot
		planet.set_focus(pilot.camera)
		if hud_node != null:
			hud_node.pilot_node = pilot
	else:
		if pilot.global_position.distance_to(ship.global_position) > 7.0:
			return  # walk back to the ship first
		origin.focus = ship
		planet.set_focus(cam)
		if hud_node != null:
			hud_node.pilot_node = null
		ship.controls_enabled = true
		cam.current = true
		cam.snap()
		pilot.queue_free()
		pilot = null


# ----------------------------------------------------------------- world

func _place_ship_at_spawn() -> void:
	var h := planet.gen.height_at(_spawn_dir)
	var pos := _spawn_dir * (planet.cfg.radius + h + 140.0)
	var east := _spawn_dir.cross(Vector3.UP)
	if east.length_squared() < 1e-4:
		east = _spawn_dir.cross(Vector3.RIGHT)
	east = east.normalized()
	var basis := Basis.looking_at(east, _spawn_dir).orthonormalized()
	ship.spawn_transform = Transform3D(basis, pos)
	ship.global_transform = ship.spawn_transform
	ship.velocity = east * 55.0


func _setup_sun() -> void:
	sun = DirectionalLight3D.new()
	sun.name = "Sun"
	sun.light_energy = 1.55   # brighter direct sun so cast shadows read with contrast
	sun.light_color = Color(1.0, 0.965, 0.92)
	sun.shadow_enabled = true
	# Shadow RESOLUTION is the real lever for the acne-vs-peter-pan fight. A big
	# 16384 atlas (project.godot) packed onto a tight 2000 m range gives tiny
	# texels near the camera, so a LOW bias attaches the shadow at the contact
	# (gap ~ bias x texel -> millimetres) WITHOUT acne (fine depth precision).
	# Costs GPU (4x the 8192 fill) — the HUD FPS readout shows it.
	sun.directional_shadow_max_distance = 2000.0
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_blend_splits = true
	# Low bias so the shadow CONNECTS at the contact; the high resolution keeps
	# it acne-free. (2.0 erased small shadows; 0.3 detached them; 0.1 + this
	# resolution attaches them cleanly.)
	sun.shadow_normal_bias = 0.1
	sun.shadow_bias = 0.02
	# Hard shadows (no penumbra): a soft sun without TAA shimmers/dithers in
	# motion. 0 = crisp, temporally stable. (The shadow lab uses TAA so it can
	# still show soft shadows for study.)
	sun.light_angular_distance = 0.0
	add_child(sun)
	# Mid-morning light over the spawn coast.
	var east := _spawn_dir.cross(Vector3.UP).normalized()
	var to_sun := (_spawn_dir * 0.55 + east * 0.84).normalized()
	sun.global_transform.basis = Basis.looking_at(-to_sun, Vector3.UP).orthonormalized()
	_make_sun_body()


## A real star: a big emissive sphere far out in the light direction (its
## position is refreshed each frame from sun_dir, so it tracks the day cycle
## and the floating origin). The WorldEnvironment glow blooms it.
func _make_sun_body() -> void:
	if DevProbe.is_disabled("sunbody"):
		return
	var mesh := SphereMesh.new()
	mesh.radius = SUN_RADIUS
	mesh.height = SUN_RADIUS * 2.0
	mesh.radial_segments = 64
	mesh.rings = 32
	var noise := NoiseTexture3D.new()
	noise.width = 64
	noise.height = 64
	noise.depth = 64
	noise.seamless = true
	var fn := FastNoiseLite.new()
	fn.seed = 7
	fn.noise_type = FastNoiseLite.TYPE_SIMPLEX
	fn.fractal_type = FastNoiseLite.FRACTAL_FBM
	fn.fractal_octaves = 4
	fn.frequency = 0.05
	noise.noise = fn
	var smat := ShaderMaterial.new()
	smat.shader = preload("res://shaders/sun.gdshader")
	smat.set_shader_parameter("sun_noise", noise)
	smat.set_shader_parameter("intensity", 5.5)
	sun_body = MeshInstance3D.new()
	sun_body.name = "SunBody"
	sun_body.mesh = mesh
	sun_body.material_override = smat
	sun_body.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(sun_body)


func _setup_environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	var mat := ShaderMaterial.new()
	mat.shader = STARFIELD
	sky.sky_material = mat
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.55, 0.65, 0.8)
	env.ambient_light_energy = 0.12
	# AgX handles saturated greens and bright sky far more photographically
	# than Filmic; SSAO grounds the ravines (it affects the direct sun via
	# light_affect since terrain ambient is shader-side).
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.tonemap_exposure = 1.25
	env.ssao_enabled = true
	env.ssao_radius = 6.0
	env.ssao_intensity = 2.6
	env.ssao_light_affect = 0.6
	env.glow_enabled = true
	env.glow_intensity = 0.55
	env.glow_strength = 1.0
	env.glow_hdr_threshold = 1.05
	env.glow_bloom = 0.04
	# Aerial-perspective haze: ONLY the distant surface fades into the sky colour
	# for depth — the near field stays crisp. DEPTH mode (not exponential, which
	# accumulates from the camera and washes the foreground): no haze within
	# fog_depth_begin, ramping toward the far distance. The max opacity is driven
	# by air density each frame (_process) → present at the surface, zero in
	# space. The sky dome itself stays clear (fog_sky_affect 0).
	env.fog_enabled = true
	env.fog_mode = Environment.FOG_MODE_DEPTH
	env.fog_depth_begin = 3200.0   # crisp within ~3 km so looking down a slope at
	env.fog_depth_end = 16000.0    # the valley below stays clear, not a hazy wash
	env.fog_depth_curve = 2.0      # quadratic: stays light through mid-distance, concentrates far
	env.fog_density = 0.0          # max-opacity scale (0..1), air-gated in _process
	# Lower aerial-perspective + a dimmer fog colour so the haze doesn't glow
	# bright-sky-blue over dark/dusk terrain when looking downhill.
	env.fog_aerial_perspective = 0.4
	env.fog_sky_affect = 0.0
	env.fog_light_color = Color(0.52, 0.60, 0.72)
	env.fog_sun_scatter = 0.18
	# Cinematic grade: a little contrast, pull the neon green back.
	env.adjustment_enabled = true
	env.adjustment_brightness = 1.0
	env.adjustment_contrast = 1.12
	env.adjustment_saturation = 0.85
	var we := WorldEnvironment.new()
	we.environment = env
	_setup_god_rays(we)
	add_child(we)
	env_ref = env
	_setup_vignette()


## Screen-space crepuscular rays. A single compute CompositorEffect radial-blurs
## the depth buffer toward the sun, so light streams AROUND the hard-surface
## occluders the volumetric cloud shader can't see: ring asteroids, the moon,
## mountains, boulders and the capital ship. Fed each frame by _update_god_rays().
func _setup_god_rays(we: WorldEnvironment) -> void:
	if DevProbe.is_disabled("godrays"):
		return
	_god_rays = GodRaysEffect.new()
	var comp := Compositor.new()
	comp.compositor_effects = [_god_rays]
	we.compositor = comp


## Always-on subtle vignette (CanvasLayer under the HUD; invisible in XR).
func _setup_vignette() -> void:
	var layer := CanvasLayer.new()
	layer.name = "Vignette"
	layer.layer = 0
	var rect := ColorRect.new()
	rect.anchor_right = 1.0
	rect.anchor_bottom = 1.0
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var smat := ShaderMaterial.new()
	smat.shader = VIGNETTE
	rect.material = smat
	layer.add_child(rect)
	add_child(layer)


## Full-screen relativistic post (Doppler tint / beaming / motion streak). On a
## CanvasLayer at layer 0 — BELOW the HUD's layer (1) — so it reads the 3D frame
## into SCREEN_TEXTURE but the HUD draws on top of it, staying undistorted. The
## shader is an identity pass-through until rel_beta rises (drive engaged), so it
## costs ~nothing in normal flight. (CanvasLayers don't render in XR; in VR only
## the starfield aberration shows, which suits comfort.)
func _setup_relativity_post() -> void:
	var layer := CanvasLayer.new()
	layer.name = "RelativityPost"
	layer.layer = 0
	var rect := ColorRect.new()
	rect.anchor_right = 1.0
	rect.anchor_bottom = 1.0
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.visible = false                  # only while the drive is warping
	var smat := ShaderMaterial.new()
	smat.shader = RELATIVITY_POST
	rect.material = smat
	layer.add_child(rect)
	add_child(layer)
	_rel_rect = rect


func _add_drone(body: Planet, anchor: Vector3, alt: float, seed_v: int) -> Drone:
	var d := Drone.new()
	d.setup(body, ship, pool, anchor, alt, seed_v)
	universe.add_child(d)
	d.destroyed.connect(func(dr): drones.erase(dr))
	drones.append(d)
	return d


# ---------------------------------------------------------- contract loop

## The hub: a dock zone at the capital ship (or above spawn if it failed to
## load). Docking opens the contract board + upgrades and turns in finished jobs.
func _spawn_dock() -> void:
	dock_zone = DockZone.new()
	dock_zone.name = "DockZone"
	dock_zone.ship = ship
	universe.add_child(dock_zone)
	if capital_ship != null:
		dock_zone.global_position = capital_ship.global_position
	else:
		dock_zone.global_position = planet.global_position \
			+ _spawn_dir * (planet.cfg.radius + 9000.0)
	ship.beacon_ref = dock_zone   # cockpit holo points at the dock


func _body_for(name: String) -> Planet:
	match name:
		"MOON":
			return moon if moon != null else planet
		"GASGIANT":
			return gas_giant if gas_giant != null else planet
		_:
			return planet


## A direction on the target body to drop the contract objective (deterministic
## from the seed so a re-frame is stable; sun-lit side).
func _contract_dir(c: Dictionary) -> Vector3:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(c)
	var sd := sun.global_transform.basis.z
	var t := sd.cross(Vector3.UP).normalized()
	return (sd + t * rng.randf_range(-0.5, 0.5)
		+ Vector3.UP * rng.randf_range(-0.3, 0.3)).normalized()


func _accept_offer(i: int) -> void:
	if not GameState.docked or not GameState.active.is_empty():
		return
	var c := GameState.accept(i)
	if not c.is_empty():
		_start_contract(c)


func _buy(id: String) -> void:
	if GameState.docked and GameState.buy_upgrade(id):
		ship.apply_upgrades(GameState.upgrades)


func _start_contract(c: Dictionary) -> void:
	_clear_objective()
	var body := _body_for(c.body)
	var dir := _contract_dir(c)
	if c.type == "bounty":
		var base := body.cfg.radius + (5000.0 if c.body == "GASGIANT" else 900.0)
		var rng := RandomNumberGenerator.new()
		rng.seed = hash(c) + 1
		for k in range(c.count):
			var a := (dir + Vector3(rng.randf_range(-0.04, 0.04),
				rng.randf_range(-0.04, 0.04), rng.randf_range(-0.04, 0.04))).normalized()
			var alt := base - body.cfg.radius + rng.randf_range(0.0, 600.0)
			# Drone reports its own death to GameState.on_drone_killed() → bounty
			# progress; no extra connect (that would double-count).
			_add_drone(body, a, alt, 7000 + k)
	else:
		_survey_poi = SurveyPOI.new()
		_survey_poi.ship = ship
		universe.add_child(_survey_poi)
		var sr := body.cfg.radius + (6000.0 if c.body == "GASGIANT" else 700.0)
		_survey_poi.global_position = body.global_position + dir * sr


func _clear_objective() -> void:
	for d in drones.duplicate():
		d.queue_free()
	drones.clear()
	if _survey_poi != null:
		_survey_poi.queue_free()
		_survey_poi = null


func _on_active_changed() -> void:
	if GameState.active.is_empty():        # turned in
		_clear_objective()


## What the HUD points its objective marker at: the dock (idle / job done) or the
## active job's location, plus a label + survey scan progress.
func objective_info() -> Dictionary:
	if dock_zone == null:
		return {}
	if GameState.phase == GameState.Phase.DONE:
		return {"pos": dock_zone.global_position, "label": "RETURN TO DOCK", "scan": -1.0}
	if GameState.active.is_empty():
		return {"pos": dock_zone.global_position, "label": "DOCK FOR CONTRACTS", "scan": -1.0}
	var c: Dictionary = GameState.active
	if c.type == "survey":
		var sp := _survey_poi.global_position if _survey_poi != null \
			else _body_for(c.body).global_position
		var prog := _survey_poi.scan_progress if _survey_poi != null else 0.0
		return {"pos": sp, "label": "SURVEY", "scan": prog}
	var left: int = c.count - GameState.drones_killed
	return {"pos": _body_for(c.body).global_position,
		"label": "BOUNTY  %d left" % maxi(left, 0), "scan": -1.0}


## A cratered rocky moon parked in orbit ~50 km out — the same Planet class,
## a different PlanetConfig (no ocean/air/clouds, craters, low gravity).
## Reachable with the space drive; the ship feels its gravity near it.
func _spawn_moon() -> void:
	if DevProbe.is_disabled("moon"):
		return
	moon = Planet.new(PlanetConfig.make_moon())
	moon.name = "Moon"
	universe.add_child(moon)
	var side := _spawn_dir.cross(Vector3.UP).normalized()
	var dir := (side + _spawn_dir * 0.35).normalized()
	moon.global_position = planet.global_position + dir * (planet.cfg.radius + 50000.0)
	moon.set_focus(cam)


## A SECOND moon (~86 km out, other side of the sky): same dimensions as the
## first, but its terrain comes from a baked height-map image (moon2_field.res
## via tools/bake_moon2_field.gd) instead of the procedural crater bake.
func _spawn_moon2() -> void:
	if DevProbe.is_disabled("moon2"):
		return
	moon2 = Planet.new(PlanetConfig.make_moon2())
	moon2.name = "Moon2"
	universe.add_child(moon2)
	var side := _spawn_dir.cross(Vector3.UP).normalized()
	var dir := (side * 0.3 - _spawn_dir * 0.9).normalized()
	moon2.global_position = planet.global_position + dir * (planet.cfg.radius + 80000.0)
	moon2.set_focus(cam)


## A Saturn-like gas giant parked far out (~300 km, reach it with the space
## drive). Fly INTO its deep banded storm clouds down to the solid nucleus; an
## asteroid ring circles it (built in Planet when ring_inner/outer are set).
func _spawn_gas_giant() -> void:
	if DevProbe.is_disabled("gasgiant"):
		return
	gas_giant = Planet.new(PlanetConfig.make_gas_giant())
	gas_giant.name = "GasGiant"
	universe.add_child(gas_giant)
	var side := _spawn_dir.cross(Vector3.UP).normalized()
	var dir := (-side + _spawn_dir * 0.25).normalized()   # opposite side from the moon
	gas_giant.global_position = planet.global_position + dir * (planet.cfg.radius + 300000.0)
	gas_giant.set_focus(cam)


## Capital ship (Blender blockout, res://assets/capital_ship.glb): a huge
## structure parked in orbit above the spawn area, oriented along its orbital
## tangent. Under Universe so the floating origin moves it with everything.
func _spawn_capital_ship() -> void:
	var path := "res://assets/capital_ship.glb"
	if not ResourceLoader.exists(path):
		return
	capital_ship = (load(path) as PackedScene).instantiate()
	capital_ship.name = "CapitalShip"
	universe.add_child(capital_ship)

	# Scale the imported blockout to a capital-ship size by its longest axis.
	var aabb := _visual_aabb(capital_ship)
	var longest := maxf(aabb.size.x, maxf(aabb.size.y, aabb.size.z))
	var sc := 1700.0 / maxf(longest, 0.01)        # ~1.7 km long

	# Orbit pose: up and off to one side of the spawn, bow along the tangent.
	var east := _spawn_dir.cross(Vector3.UP).normalized()
	var dir := (_spawn_dir * 0.82 + east * 0.55).normalized()
	var pos := planet.global_position + dir * (planet.cfg.radius + 9000.0)
	var radial := (pos - planet.global_position).normalized()
	var tang := radial.cross(Vector3.UP).normalized()
	if tang.length_squared() < 0.1:
		tang = radial.cross(Vector3.RIGHT).normalized()
	var basis := Basis(tang, radial, tang.cross(radial)).orthonormalized()
	capital_ship.global_transform = Transform3D(basis.scaled(Vector3.ONE * sc), pos)


func _visual_aabb(root: Node) -> AABB:
	var out := AABB()
	var first := true
	for n in _all_mesh_instances(root):
		var a: AABB = n.mesh.get_aabb()
		a = (root.global_transform.affine_inverse() * n.global_transform) * a
		if first:
			out = a
			first = false
		else:
			out = out.merge(a)
	return out


func _all_mesh_instances(n: Node) -> Array:
	var r: Array = []
	if n is MeshInstance3D and (n as MeshInstance3D).mesh != null:
		r.append(n)
	for c in n.get_children():
		r.append_array(_all_mesh_instances(c))
	return r


# ----------------------------------------------------------------- probes

func _setup_probe(probe: String) -> void:
	ship.invulnerable = true
	var r := planet.cfg.radius
	var up := _spawn_dir
	var east := up.cross(Vector3.UP).normalized()
	match probe:
		"overview":
			_freeze_at(up * (r + 8800.0), -up, east)
		"sun":
			# Above the atmosphere, looking straight at the star (cockpit so
			# the chase ship doesn't block it).
			_freeze_at(up * (r + 5500.0), sun.global_transform.basis.z, up)
			ship.set_cockpit_mode(true)
		"farview":
			# 130 km out (well beyond the old 90 km far plane), looking back.
			var fpos := (up + east * 0.3).normalized() * (r + 130000.0)
			_freeze_at(fpos, (-fpos).normalized(), up)
		"moon":
			if moon != null:
				var mrel := moon.global_position - planet.global_position
				# View the SUN-LIT hemisphere (sun_dir points toward the sun).
				var sdir := sun.global_transform.basis.z
				var msd := sdir.cross(Vector3.UP).normalized()
				var camrel := mrel + sdir * (moon.cfg.radius + 1400.0) + msd * 1700.0
				_freeze_at(camrel, (mrel - camrel).normalized(), Vector3.UP)
		"moonsurf":
			if moon != null:
				# Top-down over a point near the TERMINATOR (sun grazing the
				# surface → long crater shadows, like the reference photo).
				var mrel := moon.global_position - planet.global_position
				var sdir := sun.global_transform.basis.z
				var term := sdir.cross(Vector3.UP).normalized()   # ~90° from the sun
				var mup := (term + Vector3.UP * 0.2).normalized()
				var mh := moon.gen.height_at(mup)
				var cam0 := mrel + mup * (moon.cfg.radius + mh + 520.0)
				_freeze_at(cam0, (-mup + sdir * 0.18).normalized(), sdir)
		"moon2":
			if moon2 != null:
				var mrel := moon2.global_position - planet.global_position
				var sdir := sun.global_transform.basis.z
				var msd := sdir.cross(Vector3.UP).normalized()
				var camrel := mrel + sdir * (moon2.cfg.radius + 1400.0) + msd * 1700.0
				_freeze_at(camrel, (mrel - camrel).normalized(), Vector3.UP)
		"moon2surf":
			if moon2 != null:
				# Top-down near the terminator: grazing sun -> long relief shadows.
				var mrel := moon2.global_position - planet.global_position
				var sdir := sun.global_transform.basis.z
				var term := sdir.cross(Vector3.UP).normalized()
				var mup := (term + Vector3.UP * 0.2).normalized()
				var mh := moon2.gen.height_at(mup)
				var cam0 := mrel + mup * (moon2.cfg.radius + mh + 520.0)
				_freeze_at(cam0, (-mup + sdir * 0.18).normalized(), sdir)
		"capitalship":
			if capital_ship != null:
				var cpos := capital_ship.global_position - planet.global_position
				var radial := cpos.normalized()
				var side := radial.cross(Vector3.UP).normalized()
				var campos := cpos + side * 1300.0 + radial * 350.0 - radial.cross(side) * 600.0
				_freeze_at(campos, (cpos - campos).normalized(), radial)
				ship.set_cockpit_mode(true)
		"warp":
			# Deep space looking toward the moon, with the heading along the
			# view so the star field aberrates toward screen centre. Force the
			# relativistic visuals on (a probe can't hold G). --warp-beta=0
			# captures the same framing with the effect off (before/after).
			var wpos := up * (r + 16000.0)
			var look := east
			if moon != null:
				var mrel := moon.global_position - planet.global_position
				wpos = mrel * 0.5 + up * 2500.0
				look = (mrel - wpos).normalized()
			_freeze_at(wpos, look, up)
			ship.set_cockpit_mode(true)
			DevProbe.force_warp = DevProbe.probe_warp_beta
			DevProbe.force_warp_dir = look
		"gasgiant":
			if gas_giant != null:
				# Equatorial sun-lit view (world Y = up) so the latitude bands read
				# as horizontal Saturn stripes, ~60 km off the cloud-tops.
				var rel := gas_giant.global_position - planet.global_position
				var sdir := sun.global_transform.basis.z
				var sflat := (sdir - Vector3.UP * sdir.dot(Vector3.UP)).normalized()
				var cam0 := rel + sflat * (gas_giant.cfg.radius + 60000.0) + Vector3.UP * 7000.0
				_freeze_at(cam0, (rel - cam0).normalized(), Vector3.UP)
				ship.set_cockpit_mode(true)
		"gasstorm":
			if gas_giant != null:
				# Inside the gas (mid-depth), looking along the bands.
				var rel := gas_giant.global_position - planet.global_position
				var gdir := (_spawn_dir + Vector3.UP * 0.2).normalized()
				var cam0 := rel + gdir * (gas_giant.cfg.radius * 0.55)
				_freeze_at(cam0, gdir.cross(Vector3.UP).normalized(), gdir)
				ship.set_cockpit_mode(true)
		"nucleus":
			if gas_giant != null:
				# Right next to the solid core, deep inside the gas.
				var rel := gas_giant.global_position - planet.global_position
				var ndir := Vector3(1.0, 0.35, 0.2).normalized()
				var cam0 := rel + ndir * (gas_giant.cfg.nucleus_radius + 1800.0)
				_freeze_at(cam0, (rel - cam0).normalized(), Vector3.UP)
				ship.set_cockpit_mode(true)
		"ring":
			if gas_giant != null:
				# In the ring band, just above the plane, looking along it toward
				# the gas giant: near asteroids stream by, the flat disc beyond.
				var rel := gas_giant.global_position - planet.global_position
				var rmid := (gas_giant.cfg.ring_inner + gas_giant.cfg.ring_outer) * 0.5
				var cam0 := rel + Vector3(rmid, 400.0, 0.0)
				_freeze_at(cam0, Vector3(-0.5, -0.05, 1.0).normalized(), Vector3.UP)
				ship.set_cockpit_mode(true)
		"dock":
			# At the dock → the contract board renders.
			if dock_zone != null:
				var dp := dock_zone.global_position - planet.global_position
				var cpos := dp - east * 380.0 + up * 90.0
				_freeze_at(cpos, (dp - cpos).normalized(), up)
				ship.set_cockpit_mode(false)
		"survey":
			# Force a survey job, sit at the POI mid-scan → marker + scan bar.
			var sc := {"type": "survey", "body": "PLANET", "count": 0,
				"done": false, "name": "Survey the anomaly", "reward": 240}
			GameState.active = sc
			GameState.phase = GameState.Phase.ACTIVE
			_start_contract(sc)
			if _survey_poi != null:
				_survey_poi.scan_progress = 0.5
				var pp := _survey_poi.global_position - planet.global_position
				var cpos := pp - east * 160.0 + up * 30.0
				_freeze_at(cpos, (pp - cpos).normalized(), up)
				ship.set_cockpit_mode(false)
		"bounty":
			# Force a 1-hostile bounty + auto-fire (like killtest); PASS when the
			# kill marks the contract DONE — verifies the full bounty path.
			var bc := {"type": "bounty", "body": "PLANET", "count": 1,
				"done": false, "name": "Clear 1 hostile", "reward": 220}
			GameState.active = bc
			GameState.phase = GameState.Phase.ACTIVE
			GameState.register_drones(1)
			var banchor := (up + east * (300.0 / r)).normalized()
			var bdr := _add_drone(planet, banchor, 400.0, 1)
			bdr.speed = 0.0
			bdr.orbit_radius = 0.0
			GameState.active_changed.connect(func() -> void:
				if GameState.phase == GameState.Phase.DONE:
					print("[bounty] PASS — objective complete (return to dock)"))
			var bdpos := planet.global_position + banchor * (r + 400.0)
			var bspos := bdpos - east * 240.0 + up * 4.0
			ship.frozen = true
			ship.auto_fire = true
			ship.global_transform = Transform3D(
				Basis.looking_at((bdpos - bspos).normalized(), up).orthonormalized(), bspos)
		"surface":
			var h := planet.gen.height_at(up)
			var north := up.cross(east).normalized()
			_freeze_at(up * (r + h + 130.0), (north - up * 0.06).normalized(), up)
		"map":
			var h2 := planet.gen.height_at(up)
			_freeze_at(up * (r + h2 + 2600.0), -up, east)
		"clouds":
			_freeze_at(up * (r + 880.0), (east + up * 0.18).normalized(), up)
		"tops":
			# Just above the cloud tops looking along the band — the
			# "rays don't reach me" vantage from the user's diagram.
			_freeze_at(up * (r + 1180.0), (east - up * 0.05).normalized(), up)
		"space":
			# Pitch well down: from 4 km up the horizon sits ~50 deg below level.
			_freeze_at(up * (r + 4200.0), (east - up * 1.05).normalized(), up)
		"combat":
			var t1 := up.cross(Vector3.UP).normalized()
			var combat_dir := (up + t1 * (1100.0 / r)).normalized()
			var ch := maxf(planet.gen.height_at(combat_dir), 0.0)
			_freeze_at(combat_dir * (r + ch + 420.0), t1, combat_dir)
		"ascent":
			ship.autopilot = true
			Engine.time_scale = 2.0
		"cockpit":
			var hc := planet.gen.height_at(up)
			_freeze_at(up * (r + hc + 320.0), east, up)
			ship.set_cockpit_mode(true)
		"walk":
			# Park on the ground, step out, look back at the ship.
			var hw := maxf(planet.gen.height_at(up), 0.0)
			ship.global_transform = Transform3D(
				Basis.looking_at(east, up).orthonormalized(),
				planet.global_position + up * (r + hw + 2.5))
			ship.velocity = Vector3.ZERO
			ship.throttle = 0.0
			call_deferred("_toggle_pilot")
			call_deferred("_face_pilot_at_ship")
		"scar":
			# Hover over the single most-eroded cell of the bake — the
			# hottest spot for any reconstruction artifact.
			var pt: ErosionPatch = planet.gen.patch
			if pt != null:
				var bi := 0
				var bv := -1.0
				for ii in range(0, pt.erosion.size(), 3):
					if pt.erosion[ii] > bv:
						bv = pt.erosion[ii]
						bi = ii
				var gn := pt.grid_n
				var mx := (float(bi % gn) / float(gn - 1) - 0.5) * 2.0 * pt.extent_m
				var my := (float(bi / gn) / float(gn - 1) - 0.5) * 2.0 * pt.extent_m
				var sdir := ErosionPatch.exp_map(pt.center, pt.t1, pt.t2, mx, my, r)
				var sh := planet.gen.height_at(sdir)
				var tang := sdir.cross(Vector3.UP).normalized()
				print("[probe] scar at ero=%.2f h=%.0fm" % [bv, sh])
				_freeze_at(sdir * (r + sh + 230.0) - tang * 420.0,
					(tang - sdir * 0.55).normalized(), sdir)
		"erosion":
			# Oblique over the eroded valley: the money shot for channels.
			var hh := planet.gen.height_at(up)
			var north2 := up.cross(east).normalized()
			_freeze_at(up * (r + hh + 950.0) - north2 * 1300.0,
				(north2 - up * 0.58).normalized(), up)
		"ground":
			# Near-landed: proves the metre-scale rock detail and deep LOD.
			var gdir := (up + east * (700.0 / r)).normalized()
			var gh := planet.gen.height_at(gdir)
			var north3 := gdir.cross(gdir.cross(Vector3.UP)).normalized()
			_freeze_at(gdir * (r + gh + 22.0),
				(north3 + gdir * 0.10).normalized(), gdir)
		"scatter":
			# Eye-level on the flattest grassy spot nearby, looking
			# horizontally across the ground — the scatter showcase.
			var sd := up
			var best_slope := 1e9
			var s1 := up.cross(Vector3.UP).normalized()
			var s2 := up.cross(s1).normalized()
			for k in range(60):
				var ang := TAU * 0.61803398875 * float(k)
				var rad := 900.0 * sqrt(float(k) / 60.0) / r
				var d := (up + (s1 * cos(ang) + s2 * sin(ang)) * rad).normalized()
				var dh := planet.gen.height_at(d)
				if dh < 8.0 or dh > 120.0:
					continue
				var sl := (planet.gen.surface_normal(d).cross(d)).length()
				if sl < best_slope:
					best_slope = sl
					sd = d
			var sh2 := planet.gen.height_at(sd)
			var seast := sd.cross(Vector3.UP).normalized()
			# First-person, aimed at the ground a few metres ahead.
			_freeze_at(sd * (r + sh2 + 2.0), (seast - sd * 0.42).normalized(), sd)
			ship.set_cockpit_mode(true)
		"rockcast":
			# Diagnostic: low oblique DOWN-view over the flattest lit spot
			# nearby, sun to the side (looking ~north, sun bears east), so
			# rock/boulder contact shadows and drifting cloud shadows read.
			var rc_dir := up
			var rc_best := 1e9
			var rc1 := up.cross(Vector3.UP).normalized()
			var rc2 := up.cross(rc1).normalized()
			for k in range(60):
				var ang2 := TAU * 0.61803398875 * float(k)
				var rad2 := 900.0 * sqrt(float(k) / 60.0) / r
				var d2 := (up + (rc1 * cos(ang2) + rc2 * sin(ang2)) * rad2).normalized()
				var dh2 := planet.gen.height_at(d2)
				if dh2 < 8.0 or dh2 > 120.0:
					continue
				var sl2 := (planet.gen.surface_normal(d2).cross(d2)).length()
				if sl2 < rc_best:
					rc_best = sl2
					rc_dir = d2
			var rh := maxf(planet.gen.height_at(rc_dir), 0.0)
			var rnorth := rc_dir.cross(east).normalized()
			# 25 m up, looking ~30 deg down across the field at the natural sun.
			_freeze_at(rc_dir * (r + rh + 25.0),
				(rnorth - rc_dir * 0.55).normalized(), rc_dir)
			ship.set_cockpit_mode(true)
		"peaks":
			# Hover close to the face of the tallest mountain in the region —
			# the worst case for silhouette spikes.
			var pk_dir := up
			var pk_h := -1e9
			var t1p := up.cross(Vector3.UP).normalized()
			var t2p := up.cross(t1p).normalized()
			for k in range(1200):
				var ang := TAU * 0.61803398875 * float(k)
				var rad := 4000.0 * sqrt(float(k) / 1200.0) / r
				var d2 := (up + (t1p * cos(ang) + t2p * sin(ang)) * rad).normalized()
				var hh2 := planet.gen.height_at(d2)
				if hh2 > pk_h:
					pk_h = hh2
					pk_dir = d2
			var side := pk_dir.cross(Vector3.UP).normalized()
			var cam_dir := (pk_dir + side * (450.0 / r)).normalized()
			var ch := planet.gen.height_at(cam_dir)
			# Stay above the local ground, never inside the slope.
			var cam_pos := cam_dir * (r + maxf(ch + 70.0, pk_h * 0.72))
			var pk_pos := pk_dir * (r + pk_h)
			print("[probe] peaks: h=%.0fm" % pk_h)
			_freeze_at(cam_pos, (pk_pos - (planet.global_position + cam_pos)).normalized(), pk_dir)
		"killtest":
			# Deterministic combat chain test: frozen ship auto-fires at a
			# static drone; PASS when the kill is reported.
			for d in drones:
				d.queue_free()
			drones.clear()
			var anchor := (up + east * (300.0 / r)).normalized()
			_add_drone(planet, anchor, 400.0, 1)
			var dr: Drone = drones[0]
			dr.speed = 0.0
			dr.orbit_radius = 0.0
			GameState.register_drones(1)
			GameState.drone_destroyed.connect(
				func(rem): print("[killtest] PASS — drone destroyed (remaining %d)" % rem))
			var dpos := planet.global_position + anchor * (r + 400.0)
			var spos := dpos - east * 240.0 + up * 4.0
			ship.frozen = true
			ship.auto_fire = true
			ship.global_transform = Transform3D(
				Basis.looking_at((dpos - spos).normalized(), up).orthonormalized(), spos)
		_:
			pass
	cam.snap()


func _face_pilot_at_ship() -> void:
	if pilot != null:
		var to_ship := ship.global_position - pilot.global_position
		var up := (pilot.global_position - planet.global_position).normalized()
		pilot._heading = (to_ship - up * to_ship.dot(up)).normalized()


func _freeze_at(pos: Vector3, fwd: Vector3, up_hint: Vector3) -> void:
	ship.frozen = true
	ship.velocity = Vector3.ZERO
	ship.global_transform = Transform3D(
		Basis.looking_at(fwd, up_hint).orthonormalized(),
		planet.global_position + pos)
