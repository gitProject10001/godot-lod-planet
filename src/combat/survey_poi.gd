class_name SurveyPOI
extends Node3D
## A survey contract's target: fly close and hold to scan it (scan_progress
## fills, faster with the scanner upgrade). At full it reports the survey done
## (GameState.on_survey_scanned). A magenta anomaly orb. Reuses the Beacon
## pattern; the HUD reads scan_progress for the bar.

const SCAN_RANGE := 360.0
const SCAN_TIME := 5.0

var ship: Ship
var scan_progress := 0.0
var done := false
var _core: MeshInstance3D


func _ready() -> void:
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.emission_enabled = true
	mat.emission = Color(0.85, 0.35, 1.0)
	mat.emission_energy_multiplier = 5.0
	mat.albedo_color = Color(0.8, 0.45, 1.0)
	var orb := SphereMesh.new()
	orb.radius = 18.0
	orb.height = 36.0
	orb.radial_segments = 5
	orb.rings = 3
	_core = MeshInstance3D.new()
	_core.mesh = orb
	_core.material_override = mat
	add_child(_core)

	var light := OmniLight3D.new()
	light.light_color = Color(0.85, 0.4, 1.0)
	light.light_energy = 6.0
	light.omni_range = 220.0
	add_child(light)


func _process(dt: float) -> void:
	_core.rotate_object_local(Vector3.UP, 1.1 * dt)
	var pulse := 1.0 + 0.18 * sin(Time.get_ticks_msec() * 0.005)
	_core.scale = Vector3.ONE * pulse
	if done or ship == null:
		return
	if ship.global_position.distance_to(global_position) < SCAN_RANGE:
		scan_progress = minf(scan_progress + dt / SCAN_TIME * ship.scan_mult, 1.0)
		if scan_progress >= 1.0:
			done = true
			GameState.on_survey_scanned()
	else:
		scan_progress = maxf(scan_progress - dt * 0.25, 0.0)   # decays if you drift off
