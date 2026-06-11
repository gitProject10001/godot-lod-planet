extends SceneTree
## Repro: does an async-generating NoiseTexture3D crash the headless dummy
## renderer when generation completes?
## Run: godot --headless --path . --script tools/stress_tex3d.gd

var _t := 0.0
var _tex: NoiseTexture3D


func _init() -> void:
	print("[t3d] creating NoiseTexture3D 64^3 seamless")
	_tex = NoiseTexture3D.new()
	_tex.width = 64
	_tex.height = 64
	_tex.depth = 64
	_tex.seamless = true
	var n := FastNoiseLite.new()
	n.seed = 1234
	n.fractal_octaves = 3
	n.frequency = 0.06
	_tex.noise = n
	print("[t3d] created, idling 30s...")


func _process(delta: float) -> bool:
	_t += delta
	if fmod(_t, 5.0) < delta:
		print("[t3d] alive at %.1fs" % _t)
	if _t > 30.0:
		print("[t3d] no crash after 30s")
		quit(0)
	return false
