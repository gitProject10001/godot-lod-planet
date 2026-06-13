class_name VRRig
extends XROrigin3D
## PCVR head-look rig (Quest 3 via Link / Air Link / Steam Link).
## The origin is glued to the ship's cockpit anchor every frame, so the
## headset gives free head-look inside the cockpit while the ship is flown
## exactly as in flat mode (mouse/keyboard). v1: VR only while piloting;
## the on-foot mode keeps the flat camera.

var ship: Ship
var xr_camera: XRCamera3D


func _ready() -> void:
	xr_camera = XRCamera3D.new()
	# CRITICAL: XRCamera3D defaults to a 4000 m far plane. The cloud and
	# atmosphere shells (and distant terrain) sit well beyond that, so the
	# default clips them away and the starfield shows through as a "cone of
	# nothing" — a VR-only artifact, since the flat ShipCamera uses 90000.
	# Match the flat camera's planes.
	xr_camera.near = 0.05
	xr_camera.far = 2000000.0
	add_child(xr_camera)
	xr_camera.current = true


func _process(_dt: float) -> void:
	if ship == null:
		return
	# Cockpit anchor: same eye point the flat cockpit camera uses. The
	# headset's own tracking offsets the camera relative to this origin,
	# so the seated pose naturally looks out over the dash.
	var b := ship.global_transform.basis
	global_transform = Transform3D(
		b, ship.global_position + b * ShipCamera.COCKPIT_EYE)
