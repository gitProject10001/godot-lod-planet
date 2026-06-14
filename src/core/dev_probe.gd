extends Node
## Development probe autoload. Lets the game be launched in scripted
## verification modes that position the ship, capture screenshots and quit.
## Usage:  godot --path . -- --probe=overview --frames=40,200 --out=dev_shots/ov
## No user args -> normal gameplay, this node does nothing.

var active: bool = false
var probe_name: String = ""
var shot_frames: PackedInt32Array = PackedInt32Array()
var out_prefix: String = "dev_shots/shot"
var disabled_features: PackedStringArray = PackedStringArray()

# Forces the relativistic space-drive visuals on for a headless capture (a probe
# can't hold the G key). 0 = off; main._update_relativity reads these.
var force_warp: float = 0.0
var force_warp_dir: Vector3 = Vector3(0, 0, 1)
var probe_warp_beta: float = 0.8   # --warp-beta= : β the "warp" probe forces

var _frame: int = 0
var _time: float = 0.0
var _quit_sec: float = -1.0
var _shots_taken: int = 0
var _quit_frame: int = -1


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--probe="):
			probe_name = arg.get_slice("=", 1)
			active = true
		elif arg.begins_with("--quit-sec="):
			_quit_sec = float(arg.get_slice("=", 1))
		elif arg.begins_with("--frames="):
			for s in arg.get_slice("=", 1).split(","):
				shot_frames.append(int(s))
		elif arg.begins_with("--out="):
			out_prefix = arg.get_slice("=", 1)
		elif arg.begins_with("--disable="):
			disabled_features = arg.get_slice("=", 1).split(",")
		elif arg.begins_with("--warp-beta="):
			probe_warp_beta = float(arg.get_slice("=", 1))
	if active and shot_frames.is_empty():
		shot_frames = PackedInt32Array([120])


func is_disabled(feature: String) -> bool:
	return feature in disabled_features


func _process(_dt: float) -> void:
	_time += _dt
	if _quit_sec > 0.0 and _time >= _quit_sec:
		print("[DevProbe] %.0fs elapsed, clean quit." % _quit_sec)
		get_tree().quit()
		_quit_sec = -1.0
	if not active:
		return
	_frame += 1
	if shot_frames.has(_frame):
		_capture("%s_f%04d.png" % [out_prefix, _frame])
	if _quit_frame > 0 and _frame >= _quit_frame:
		print("[DevProbe] done, quitting.")
		get_tree().quit()


func _capture(path: String) -> void:
	await RenderingServer.frame_post_draw
	var img: Image = get_viewport().get_texture().get_image()
	var abs_path := "res://" + path
	var dir := abs_path.get_base_dir()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	img.save_png(ProjectSettings.globalize_path(abs_path))
	print("[DevProbe] shot saved: %s (frame %d, %.0f fps)"
		% [path, _frame, Engine.get_frames_per_second()])
	_shots_taken += 1
	if _shots_taken >= shot_frames.size():
		_quit_frame = _frame + 5
