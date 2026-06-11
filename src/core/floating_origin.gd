class_name FloatingOrigin
extends Node
## Floating-origin manager. Keeps the focus node (the ship) near the world
## origin by periodically rebasing every top-level node under `universe`.
##
## Rendering and physics always happen in small coordinates; the true
## position in the star system is tracked separately in float64 components
## (GDScript floats are doubles) so precision never degrades, no matter how
## far the player travels. Anything that caches world-space positions must
## connect to `origin_shifted` and apply the delta itself.

signal origin_shifted(delta: Vector3)

## Rebase when the focus drifts further than this from the origin.
const SHIFT_THRESHOLD := 8000.0

var focus: Node3D
var universe: Node3D

# Accumulated true offset of the current origin from the star-system origin,
# kept as separate doubles to avoid Vector3 float32 truncation.
var offset_x: float = 0.0
var offset_y: float = 0.0
var offset_z: float = 0.0


func setup(p_focus: Node3D, p_universe: Node3D) -> void:
	focus = p_focus
	universe = p_universe
	# Run before everything else's physics so positions are stable for the tick.
	process_physics_priority = -100


func _physics_process(_dt: float) -> void:
	if focus == null or universe == null:
		return
	var pos := focus.global_position
	if pos.length_squared() < SHIFT_THRESHOLD * SHIFT_THRESHOLD:
		return
	var delta := -pos
	offset_x -= delta.x
	offset_y -= delta.y
	offset_z -= delta.z
	for child in universe.get_children():
		if child is Node3D:
			child.global_position += delta
	origin_shifted.emit(delta)


## True position of a node in star-system space, as 64-bit components.
func true_position_of(node: Node3D) -> Array[float]:
	var p := node.global_position
	return [offset_x + p.x, offset_y + p.y, offset_z + p.z]
