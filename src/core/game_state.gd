extends Node
## Global game state autoload: objective tracking and session flow.

signal drone_destroyed(remaining: int)
signal phase_changed(phase: int)
signal player_died()
signal player_respawned()

enum Phase { COMBAT, CLEARED, COMPLETE }

var phase: int = Phase.COMBAT
var drones_total: int = 0
var drones_killed: int = 0
var deaths: int = 0


func register_drones(count: int) -> void:
	drones_total = count
	drones_killed = 0
	phase = Phase.COMBAT


func on_drone_killed() -> void:
	drones_killed += 1
	drone_destroyed.emit(drones_total - drones_killed)
	if drones_killed >= drones_total and phase == Phase.COMBAT:
		phase = Phase.CLEARED
		phase_changed.emit(phase)


func on_beacon_reached() -> void:
	if phase == Phase.CLEARED:
		phase = Phase.COMPLETE
		phase_changed.emit(phase)


func on_player_died() -> void:
	deaths += 1
	player_died.emit()


func on_player_respawned() -> void:
	player_respawned.emit()
