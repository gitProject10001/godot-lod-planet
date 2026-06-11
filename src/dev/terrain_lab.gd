extends Node3D
## Terrain LAB: one fixed high-resolution mesh over a small area, NO LOD,
## with the generator's layers enabled one stage at a time so any artifact
## can be attributed to the exact layer that introduces it.
##
## Run:    godot --path . res://scenes/lab.tscn
## Keys:   LEFT/RIGHT step stages, SPACE auto-play, P tint erosion patch,
##         LMB-drag orbit, wheel zoom.
## Args:   -- --lab-res=384 --lab-area=1200 --lab-shots   (shots: save one
##         PNG per stage to dev_shots/lab_stage_N.png and quit — used for
##         automated visual verification.)

const STAGE_NAMES := [
	"1/7  continents + hills (base macro)",
	"2/7  + mountain belts (ridged x orogeny)",
	"3/7  + drainage incision (procedural valleys)",
	"4/7  + rivers & lakes (sea-level carve)",
	"5/7  + metre detail octaves (Nyquist-filtered)",
	"6/7  + BAKED EROSION, fine map",
	"7/7  baked erosion via COARSE mip (what mid-LOD sees)",
]

var res := 384
var area := 1600.0
var shots := false
var center_mode := "peak"    # peak | scar | spawn

var cfg: PlanetConfig
var gen: TerrainGenerator
var center_dir := Vector3.UP
var t1 := Vector3.RIGHT
var t2 := Vector3.BACK

var stage := 0
var auto_play := true
var auto_t := 0.0
var meshes: Array[MeshInstance3D] = []
var label: Label
var sun: DirectionalLight3D
var cam: Camera3D
var terrain_material: ShaderMaterial

var _yaw := -0.7
var _pitch := -0.55
var _dist := 1400.0
var _dragging := false
var _built := false
var _tint := false


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--lab-res="):
			res = int(arg.get_slice("=", 1))
		elif arg.begins_with("--lab-area="):
			area = float(arg.get_slice("=", 1))
		elif arg == "--lab-shots":
			shots = true
		elif arg.begins_with("--lab-center="):
			center_mode = arg.get_slice("=", 1)

	cfg = PlanetConfig.new()
	gen = TerrainGenerator.new(cfg)
	_pick_center()

	terrain_material = Planet.build_terrain_material(cfg, gen)

	sun = DirectionalLight3D.new()
	sun.light_energy = 1.35
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 4000.0
	add_child(sun)
	# Morning light relative to the lab's actual planet direction (the
	# terrain shader's day mask uses dot(local dir, sun_dir)).
	var to_sun := (center_dir * 0.55 + t1 * 0.84).normalized()
	sun.global_transform.basis = Basis.looking_at(-to_sun, Vector3.UP).orthonormalized()

	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	sky.sky_material = ProceduralSkyMaterial.new()
	env.sky = sky
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.tonemap_exposure = 1.25
	env.ssao_enabled = true
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	cam = Camera3D.new()
	cam.near = 0.5
	cam.far = 50000.0
	add_child(cam)
	cam.current = true

	var layer := CanvasLayer.new()
	add_child(layer)
	label = Label.new()
	label.position = Vector2(18, 12)
	label.add_theme_font_size_override("font_size", 22)
	label.add_theme_color_override("font_color", Color(0.8, 1.0, 0.9))
	layer.add_child(label)

	_build_all_stages()


## Center the lab on the tallest mountain (default), the most-eroded cell,
## or the spawn site.
func _pick_center() -> void:
	if center_mode == "peak":
		# Global scan for the highest point: the biggest mountains are the
		# worst case for every spike mechanism.
		var best_h := -1e9
		for k in range(4000):
			var t := float(k) / 4000.0
			var inc := acos(1.0 - 2.0 * t)
			var az := TAU * 0.61803398875 * float(k)
			var d := Vector3(sin(inc) * cos(az), cos(inc), sin(inc) * sin(az))
			var hh := gen.height_at(d)
			if hh > best_h:
				best_h = hh
				center_dir = d
		print("[lab] peak center, h=%.0fm" % best_h)
		t1 = center_dir.cross(Vector3.UP).normalized()
		t2 = center_dir.cross(t1).normalized()
		return
	if center_mode == "spawn" or gen.patch == null:
		center_dir = gen.find_spawn_site()
		t1 = center_dir.cross(Vector3.UP).normalized()
		t2 = center_dir.cross(t1).normalized()
		return
	if gen.patch != null:
		var pt := gen.patch
		var bi := 0
		var bv := -1.0
		for i in range(0, pt.erosion.size(), 3):
			if pt.erosion[i] > bv:
				bv = pt.erosion[i]
				bi = i
		var gn := pt.grid_n
		var mx := (float(bi % gn) / float(gn - 1) - 0.5) * 2.0 * pt.extent_m
		var my := (float(bi / gn) / float(gn - 1) - 0.5) * 2.0 * pt.extent_m
		center_dir = ErosionPatch.exp_map(pt.center, pt.t1, pt.t2, mx, my, cfg.radius)
	else:
		center_dir = gen.find_spawn_site()
	t1 = center_dir.cross(Vector3.UP).normalized()
	t2 = center_dir.cross(t1).normalized()


func _build_all_stages() -> void:
	var spacing := area / float(res)
	for s in range(1, 8):
		label.text = "building stage %d/7 …" % s
		await get_tree().process_frame
		var mesh := _build_stage_mesh(s, spacing)
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.material_override = terrain_material
		# Vertices are planet-local; offset the node so the lab area sits at
		# the world origin (and NODE_POSITION_WORLD = planet centre for the
		# shader, exactly like game chunks).
		mi.position = -center_dir * cfg.radius
		mi.visible = false
		add_child(mi)
		meshes.append(mi)
	_built = true
	_set_stage(6 if not shots else 0)
	if shots:
		await _do_shots()


func _build_stage_mesh(p_stage: int, spacing: float) -> ArrayMesh:
	var n := res
	var hres := n + 3
	var pts := PackedVector3Array()
	pts.resize(hres * hres)
	# Threaded rows (holder pattern), exactly like the baker.
	var rows_per := 24
	var flights: Array = []
	var r0 := 0
	while r0 < hres:
		var cnt := mini(rows_per, hres - r0)
		var holder: Array = []
		var tid := WorkerThreadPool.add_task(
			_rows_task.bind(r0, cnt, hres, p_stage, spacing, holder))
		flights.append([tid, holder, r0, cnt])
		r0 += cnt
	for f in flights:
		WorkerThreadPool.wait_for_task_completion(f[0])
		var rows: PackedVector3Array = f[1][0]
		for k in range(rows.size()):
			pts[f[2] * hres + k] = rows[k]

	var verts := PackedVector3Array()
	verts.resize((n + 1) * (n + 1))
	var norms := PackedVector3Array()
	norms.resize((n + 1) * (n + 1))
	for j in range(n + 1):
		var row := (j + 1) * hres
		var vrow := j * (n + 1)
		for i in range(n + 1):
			var idx := row + i + 1
			var pp := pts[idx]
			verts[vrow + i] = pp
			var du := pts[idx + 1] - pts[idx - 1]
			var dv := pts[idx + hres] - pts[idx - hres]
			var nn := du.cross(dv)
			if nn.length_squared() > 1e-12:
				nn = nn.normalized()
			else:
				nn = pp.normalized()
			if nn.dot(pp) < 0.0:
				nn = -nn
			norms[vrow + i] = nn

	var indices := PackedInt32Array()
	indices.resize(n * n * 6)
	var k2 := 0
	for j in range(n):
		for i in range(n):
			var a := j * (n + 1) + i
			var b := a + 1
			var c2 := a + (n + 1)
			var d := c2 + 1
			indices[k2] = a; indices[k2 + 1] = c2; indices[k2 + 2] = b
			indices[k2 + 3] = b; indices[k2 + 4] = c2; indices[k2 + 5] = d
			k2 += 6

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


func _rows_task(r0: int, cnt: int, hres: int, p_stage: int, spacing: float,
		holder: Array) -> void:
	var rows := PackedVector3Array()
	rows.resize(cnt * hres)
	var half := area * 0.5
	var step := area / float(res)
	for j in range(cnt):
		var my := (float(r0 + j - 1)) * step - half
		for i in range(hres):
			var mx := (float(i - 1)) * step - half
			var dir := ErosionPatch.exp_map(center_dir, t1, t2, mx, my, cfg.radius)
			var h := gen.height_at(dir, spacing, p_stage)
			rows[j * hres + i] = dir * (cfg.radius + h)
	holder.append(rows)


func _set_stage(s: int) -> void:
	stage = clampi(s, 0, 6)
	for i in range(meshes.size()):
		meshes[i].visible = (i == stage)
	label.text = "TERRAIN LAB — %s\n[<-/->] step   [SPACE] auto %s   [P] patch tint   res %d (%.1f m/vert), no LOD" \
		% [STAGE_NAMES[stage], "ON" if auto_play else "off", res, area / float(res)]


func _do_shots() -> void:
	for s in range(7):
		_set_stage(s)
		for _i in range(8):
			await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var img := get_viewport().get_texture().get_image()
		img.save_png(ProjectSettings.globalize_path("res://dev_shots/lab_stage_%d.png" % (s + 1)))
		print("[lab] saved dev_shots/lab_stage_%d.png" % (s + 1))
	get_tree().quit()


func _process(dt: float) -> void:
	RenderingServer.global_shader_parameter_set("sun_dir", sun.global_transform.basis.z)
	RenderingServer.global_shader_parameter_set("sun_energy", 1.0)
	if _built and auto_play and not shots:
		auto_t += dt
		if auto_t > 2.8:
			auto_t = 0.0
			_set_stage((stage + 1) % 7)
	# Orbit camera around the lab origin.
	var up := center_dir
	var fwd := (t1 * cos(_yaw) + t2 * sin(_yaw)) * cos(_pitch) + up * sin(_pitch)
	var pos := -fwd * _dist + up * 120.0
	cam.global_transform = Transform3D(
		Basis.looking_at(up * 60.0 - pos, up).orthonormalized(), pos)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT:
			_dragging = event.pressed
		elif event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
			_dist = maxf(_dist / 1.15, 150.0)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
			_dist = minf(_dist * 1.15, 12000.0)
	elif event is InputEventMouseMotion and _dragging:
		_yaw += event.relative.x * 0.005
		_pitch = clampf(_pitch - event.relative.y * 0.004, -1.35, 0.5)
	elif event is InputEventKey and event.pressed and _built:
		if event.keycode == KEY_RIGHT:
			auto_play = false
			_set_stage((stage + 1) % 7)
		elif event.keycode == KEY_LEFT:
			auto_play = false
			_set_stage((stage + 6) % 7)
		elif event.keycode == KEY_SPACE:
			auto_play = not auto_play
			_set_stage(stage)
		elif event.keycode == KEY_P:
			_tint = not _tint
			terrain_material.set_shader_parameter("patch_tint", _tint)
		elif event.keycode == KEY_ESCAPE:
			get_tree().quit()
