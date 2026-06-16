extends Node
## Global session state + the frontier-pilot gameplay loop: the capital ship is
## a hub that issues CONTRACTS (combat bounties / survey jobs) paying CREDITS
## toward UPGRADES that unlock harder, farther contracts as your RANK climbs.
##
## The bounty objective reuses the original register_drones / on_drone_killed /
## drone_destroyed bookkeeping (also used by the killtest probe) — a bounty is
## just "register N drones, mark done when they're all dead".

signal drone_destroyed(remaining: int)   # kept: bounty progress + killtest
signal player_died()
signal player_respawned()
signal offers_changed()
signal active_changed()
signal credits_changed()
signal docked_changed(docked: bool)
signal contract_message(text: String)    # HUD centre messages

enum Phase { IDLE, ACTIVE, DONE }         # pick a contract / in progress / return to dock

const BODIES := ["PLANET", "MOON", "GASGIANT"]
const BODY_LABEL := {
	"PLANET": "Verdant III", "MOON": "Tycho Rock", "GASGIANT": "Saturnis",
}
const UPGRADE_IDS := ["weapon", "shield", "drive", "scan"]
const UPGRADE_LABEL := {
	"weapon": "Bolt damage", "shield": "Shield cap",
	"drive": "Hyperdrive", "scan": "Scanner",
}

var phase: int = Phase.IDLE
var credits: int = 350
var rank: int = 0
var docked: bool = false
var offers: Array = []
var active: Dictionary = {}                # empty = none
var discoveries: Array = []                # survey finds (labels)
var upgrades := {"weapon": 0, "shield": 0, "drive": 0, "scan": 0}

# Bounty/killtest bookkeeping.
var drones_total: int = 0
var drones_killed: int = 0
var deaths: int = 0

var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	_rng.randomize()
	generate_offers()


# ----------------------------------------------------------- contract offers

func generate_offers() -> void:
	offers.clear()
	for i in range(3):
		offers.append(_make_contract())
	offers_changed.emit()


func _make_contract() -> Dictionary:
	var body: String = BODIES[_rng.randi() % BODIES.size()]
	var dist := 1.0 + 0.6 * float(BODIES.find(body))     # moon/gas giant pay more
	if _rng.randf() < 0.55:
		var count := 3 + rank + (_rng.randi() % 3)
		return {
			"type": "bounty", "body": body, "count": count, "done": false,
			"name": "Clear %d hostiles" % count,
			"reward": int((120 + count * 55) * dist * (1.0 + 0.15 * rank)),
		}
	return {
		"type": "survey", "body": body, "count": 0, "done": false,
		"name": "Survey the anomaly",
		"reward": int((200 + 60 * rank) * dist),
	}


func accept(i: int) -> Dictionary:
	if i < 0 or i >= offers.size() or not active.is_empty():
		return {}
	active = offers[i]
	offers.clear()
	phase = Phase.ACTIVE
	if active.type == "bounty":
		register_drones(active.count)
	offers_changed.emit()
	active_changed.emit()
	contract_message.emit("CONTRACT ACCEPTED — %s @ %s" %
		[active.name, BODY_LABEL.get(active.body, active.body)])
	return active


# ----------------------------------------------------------- objective progress

func register_drones(count: int) -> void:
	drones_total = count
	drones_killed = 0


func on_drone_killed() -> void:
	drones_killed += 1
	drone_destroyed.emit(drones_total - drones_killed)
	if phase == Phase.ACTIVE and not active.is_empty() and active.type == "bounty" \
			and drones_killed >= active.count:
		_mark_done()


func on_survey_scanned() -> void:
	if phase == Phase.ACTIVE and not active.is_empty() and active.type == "survey":
		_mark_done()


func _mark_done() -> void:
	active.done = true
	phase = Phase.DONE
	active_changed.emit()
	contract_message.emit("OBJECTIVE COMPLETE — RETURN TO THE DOCK")


# ----------------------------------------------------------- docking / reward

func set_docked(d: bool) -> void:
	if d == docked:
		return
	docked = d
	docked_changed.emit(docked)
	if docked and phase == Phase.DONE:
		_turn_in()


func _turn_in() -> void:
	credits += active.reward
	rank += 1
	if active.type == "survey":
		discoveries.append(BODY_LABEL.get(active.body, active.body) + " anomaly")
	contract_message.emit("CONTRACT COMPLETE   +%d cr" % active.reward)
	active = {}
	phase = Phase.IDLE
	credits_changed.emit()
	active_changed.emit()
	generate_offers()


# ----------------------------------------------------------- upgrades

func upgrade_cost(id: String) -> int:
	return 250 + 200 * int(upgrades.get(id, 0))


func buy_upgrade(id: String) -> bool:
	if not upgrades.has(id):
		return false
	var cost := upgrade_cost(id)
	if credits < cost:
		contract_message.emit("NOT ENOUGH CREDITS")
		return false
	credits -= cost
	upgrades[id] += 1
	credits_changed.emit()
	contract_message.emit("UPGRADE — %s Lv%d" % [UPGRADE_LABEL.get(id, id), upgrades[id]])
	return true


# ----------------------------------------------------------- player

func on_player_died() -> void:
	deaths += 1
	player_died.emit()


func on_player_respawned() -> void:
	player_respawned.emit()
