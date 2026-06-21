class_name HUD
extends Control
## Flight/combat HUD, fully procedural (draw calls only, no assets).
## Shows speed, altitude, throttle, air density (the atmo->space blend the
## flight model uses), shield/hull, target markers with lead pips, the
## orbital beacon objective and centre-screen game messages.

const COL_MAIN := Color(0.55, 0.95, 1.0, 0.9)
const COL_DIM := Color(0.55, 0.95, 1.0, 0.45)
const COL_WARN := Color(1.0, 0.45, 0.3, 0.95)
const COL_OK := Color(0.5, 1.0, 0.6, 0.9)

var ship: Ship
var planet: Planet
var drones_getter: Callable
var objective_getter: Callable    # main.objective_info(): {pos, label, scan}
var pilot_node: Pilot = null      # set while on foot: minimal walk HUD

var _font: Font
var _msg := ""
var _msg_until := 0.0
var _dmg_flash := 0.0
var _help := false
var _hint_until := 20.0


func _ready() -> void:
	_font = ThemeDB.fallback_font
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	GameState.contract_message.connect(func(t: String): _set_msg(t, 3.5))
	GameState.drone_destroyed.connect(_on_drone_down)
	if ship != null:
		ship.damaged.connect(func(_a): _dmg_flash = 1.0)
		ship.died.connect(func(): _set_msg("SHIP DESTROYED", 3.0))
		ship.respawned.connect(func(): _set_msg("REDEPLOYED", 2.0))


func _process(dt: float) -> void:
	_dmg_flash = maxf(_dmg_flash - 1.6 * dt, 0.0)
	_msg_until -= dt
	_hint_until -= dt
	if Input.is_key_pressed(KEY_TAB):
		_help = true
	elif _help:
		_help = false
	queue_redraw()


func _set_msg(m: String, dur: float) -> void:
	_msg = m
	_msg_until = dur


func _on_drone_down(remaining: int) -> void:
	if remaining > 0 and GameState.phase == GameState.Phase.ACTIVE:
		_set_msg("HOSTILE DOWN — %d LEFT" % remaining, 1.6)


func _draw() -> void:
	if ship == null or planet == null:
		return
	# Lay out against the real viewport, not the control rect: in embedded/
	# resized windows the control size can lag or mismatch, which squashed
	# the whole HUD into the top-left corner.
	var sz := get_viewport_rect().size
	var c := sz * 0.5
	var cam := get_viewport().get_camera_3d()

	# Framerate readout (top-right) so the perf cost of quality settings is visible.
	var fps := Engine.get_frames_per_second()
	var fcol := COL_OK if fps >= 55 else (Color(1.0, 0.78, 0.2) if fps >= 30 else Color(1.0, 0.3, 0.2))
	_text(Vector2(sz.x - 240.0, 16.0), "FPS %d" % int(fps), 16, fcol)

	if pilot_node != null:
		# On foot: dot reticle + context hint, keep centre messages.
		draw_circle(c, 2.0, COL_MAIN)
		var near := pilot_node.global_position.distance_to(ship.global_position) < 7.0
		_text_centered(Vector2(c.x, sz.y - 36),
			"[F] BOARD SHIP" if near else "WASD move    SHIFT run    SPACE jump", 15,
			COL_OK if near else COL_DIM)
		_draw_messages(sz)
		return

	_draw_crosshair(c)
	_draw_prograde(cam)
	_draw_flight_data(sz)
	_draw_nav(sz)
	_draw_status_bars(sz)
	_draw_targets(cam, sz)
	_draw_objective(cam, sz)
	_draw_contracts(sz)
	_draw_messages(sz)
	if _dmg_flash > 0.0:
		draw_rect(Rect2(Vector2.ZERO, sz), Color(1.0, 0.1, 0.1, 0.22 * _dmg_flash), false, 18.0)
	if _help:
		_draw_help(sz)
	elif _hint_until > 0.0 and _hint_until < 19.0:
		_text(Vector2(c.x - 110, sz.y - 18), "HOLD [TAB] FOR CONTROLS", 14, COL_DIM)


func _draw_crosshair(c: Vector2) -> void:
	# Dim while CTRL free-looking: the reticle no longer matches the guns.
	var col := COL_MAIN
	var cam := get_viewport().get_camera_3d()
	if cam is ShipCamera and (cam as ShipCamera).is_free_looking():
		col.a *= 0.25
	draw_arc(c, 14.0, 0, TAU, 24, col, 1.5, true)
	for a in [0.0, PI * 0.5, PI, PI * 1.5]:
		var d := Vector2(cos(a), sin(a))
		draw_line(c + d * 18.0, c + d * 26.0, col, 1.5, true)


func _draw_prograde(cam: Camera3D) -> void:
	var v := ship.velocity
	if v.length() < 4.0 or cam == null:
		return
	var p := ship.global_position + v.normalized() * 220.0
	if cam.is_position_behind(p):
		return
	var s := cam.unproject_position(p)
	draw_arc(s, 7.0, 0, TAU, 16, COL_OK, 1.5, true)
	draw_circle(s, 1.8, COL_OK)


func _draw_flight_data(sz: Vector2) -> void:
	var x := 28.0
	var y := sz.y - 130.0
	var body: Planet = ship.planet if ship.planet != null else planet
	var spd := ship.velocity.length()
	var agl := body.altitude_above_terrain(ship.global_position)
	var asl := (ship.global_position - body.global_position).length() - body.cfg.radius
	var air := body.air_density_at(ship.global_position)

	_text(Vector2(x, y), "SPD  %6.0f m/s" % spd, 18, COL_MAIN)
	_text(Vector2(x, y + 24), "AGL  %6.0f m" % agl, 16, COL_MAIN)
	_text(Vector2(x, y + 44), "ASL  %6.0f m" % asl, 16, COL_DIM)
	var mode := "SPACE" if air < 0.01 else "ATMO %3.0f%%" % (air * 100.0)
	_text(Vector2(x, y + 66), mode, 16, COL_OK if air < 0.01 else COL_MAIN)
	if ship.drive_active:
		_text(Vector2(x + 92, y + 66), "◆ DRIVE", 16, COL_WARN)

	# Throttle bar
	var bar := Rect2(x, y + 80, 150, 10)
	draw_rect(bar, COL_DIM, false, 1.0)
	draw_rect(Rect2(bar.position, Vector2(bar.size.x * ship.throttle, bar.size.y)),
		COL_WARN if ship.boosting else COL_MAIN)
	_text(Vector2(x + 158, y + 90), "THR %3.0f%%%s" % [ship.throttle * 100.0,
		"  BOOST" if ship.boosting else ""], 13, COL_DIM)


## NAV: distance to each body's surface + flight time at the current closing
## speed (only shown when more than one body exists, i.e. once in space).
func _draw_nav(sz: Vector2) -> void:
	if ship.bodies.size() <= 1:
		return
	var x := 28.0
	var y := 92.0
	_text(Vector2(x, y), "NAV", 13, COL_DIM)
	y += 19
	var vel := ship.velocity
	var spd := vel.length()
	for b in ship.bodies:
		var p := b as Planet
		var to := p.global_position - ship.global_position
		var d := to.length()
		var dist := maxf(d - p.cfg.radius, 0.0)
		var line := "%-9s %s" % [p.name.to_upper(), _fmt_dist(dist)]
		if dist > 1.0 and spd > 1.0:
			var closing := vel.dot(to / d)         # +ve = approaching
			if closing > 1.0:
				line += "  " + _fmt_time(dist / closing)
		_text(Vector2(x, y), line, 14, COL_MAIN if p == ship.planet else COL_DIM)
		y += 18


func _fmt_dist(m: float) -> String:
	if m >= 10000.0:
		return "%5.0f km" % (m / 1000.0)
	if m >= 1000.0:
		return "%5.1f km" % (m / 1000.0)
	return "%5.0f m" % m


func _fmt_time(s: float) -> String:
	if s >= 6000.0:
		return ">99m"
	if s >= 60.0:
		return "%dm%02ds" % [int(s) / 60, int(s) % 60]
	return "%.0fs" % s


func _draw_status_bars(sz: Vector2) -> void:
	var x := sz.x - 240.0
	var y := sz.y - 96.0
	_bar(Vector2(x, y), 190, ship.shield / 100.0, Color(0.4, 0.75, 1.0, 0.9), "SHD")
	_bar(Vector2(x, y + 26), 190, ship.hull / 100.0, COL_WARN if ship.hull < 35.0 else Color(0.8, 0.85, 0.9, 0.9), "HUL")
	var assist_txt := "ASSIST ON [T]" if ship.assist else "DRIFT [T]"
	_text(Vector2(x, y + 56), assist_txt, 14, COL_OK if ship.assist else COL_WARN)
	# Drift readout: angle between nose and velocity — explains why the
	# prograde marker sits off-nose instead of looking like a HUD bug.
	var spd := ship.velocity.length()
	if spd > 20.0:
		var drift_deg := rad_to_deg((-ship.global_transform.basis.z).angle_to(ship.velocity / spd))
		if drift_deg > 12.0:
			_text(Vector2(x, y + 76), "DRIFT %0.0f deg" % drift_deg, 14, COL_WARN)


func _bar(pos: Vector2, w: float, frac: float, col: Color, label: String) -> void:
	_text(pos + Vector2(0, 10), label, 13, COL_DIM)
	var r := Rect2(pos + Vector2(38, 0), Vector2(w - 38, 12))
	draw_rect(r, COL_DIM, false, 1.0)
	draw_rect(Rect2(r.position + Vector2(1, 1),
		Vector2((r.size.x - 2) * clampf(frac, 0, 1), r.size.y - 2)), col)


func _draw_targets(cam: Camera3D, sz: Vector2) -> void:
	var drones: Array = drones_getter.call() if drones_getter.is_valid() else []
	# Credits / rank, always; bounty counter only while a bounty runs.
	_text(Vector2(sz.x - 240, 36), "CR %d   RANK %d" % [GameState.credits, GameState.rank + 1],
		16, COL_OK)
	if not GameState.active.is_empty() and GameState.active.type == "bounty":
		_text(Vector2(sz.x - 240, 58), "HOSTILES  %d / %d" %
			[GameState.drones_total - GameState.drones_killed, GameState.drones_total], 14, COL_WARN)
	if cam == null:
		return
	var nearest: Drone = null
	var nearest_d := 1e9
	for d in drones:
		if not d.alive:
			continue
		var dist := ship.global_position.distance_to(d.global_position)
		if dist < nearest_d:
			nearest_d = dist
			nearest = d
		if dist < 2600.0 and not cam.is_position_behind(d.global_position):
			var s := cam.unproject_position(d.global_position)
			_diamond(s, 9.0, COL_WARN, 1.4)
			_text(s + Vector2(12, 4), "%0.0f m" % dist, 12, COL_WARN)
	# Lead pip: where to aim so player bolts intercept the nearest target.
	if nearest != null and nearest_d < 1200.0:
		var t := nearest_d / Ship.BOLT_SPEED
		var aim := nearest.global_position + _drone_vel(nearest) * t - ship.velocity * t
		if not cam.is_position_behind(aim):
			var sp := cam.unproject_position(aim)
			draw_arc(sp, 5.0, 0, TAU, 12, COL_WARN, 1.4, true)


func _drone_vel(d: Drone) -> Vector3:
	# Tangential orbit velocity estimate (matches Drone._physics_process).
	var center: Vector3 = d.planet.global_position + d.anchor_dir * (d.planet.cfg.radius + d.altitude)
	var radial: Vector3 = d.global_position - center
	var tangent: Vector3 = d.anchor_dir.cross(radial)
	if tangent.length_squared() < 1e-6:
		return Vector3.ZERO
	return tangent.normalized() * d.speed


## Marker + arrow to the current objective (the dock, or the active job), with
## a survey scan bar when scanning. Driven by main.objective_info().
func _draw_objective(cam: Camera3D, sz: Vector2) -> void:
	if cam == null or not objective_getter.is_valid():
		return
	var info: Dictionary = objective_getter.call()
	if info.is_empty():
		return
	var p: Vector3 = info.pos
	var label: String = info.label
	var dist := ship.global_position.distance_to(p)
	var col := COL_OK if GameState.phase != GameState.Phase.ACTIVE else COL_WARN
	var txt := "%s  %0.1f km" % [label, dist / 1000.0]
	if cam.is_position_behind(p):
		_text(Vector2(sz.x * 0.5 - 90, 70), "‹ " + txt + " ›  (behind)", 14, col)
	else:
		var s := cam.unproject_position(p)
		_diamond(s, 13.0, col, 1.8)
		_text(s + Vector2(16, 5), txt, 13, col)
	# Survey scan progress bar (centre-bottom).
	var scan: float = info.get("scan", -1.0)
	if scan >= 0.0:
		var bw := 240.0
		var bp := Vector2(sz.x * 0.5 - bw * 0.5, sz.y * 0.72)
		draw_rect(Rect2(bp, Vector2(bw, 12)), COL_DIM, false, 1.0)
		draw_rect(Rect2(bp, Vector2(bw * scan, 12)), Color(0.85, 0.45, 1.0, 0.9))
		_text_centered(Vector2(sz.x * 0.5, bp.y - 6), "SCANNING %0.0f%%" % (scan * 100.0), 14, COL_OK)


## Contract board + upgrade shop, shown while docked at the capital ship.
func _draw_contracts(sz: Vector2) -> void:
	if not GameState.docked:
		return
	var x := sz.x * 0.5 - 230.0
	var y := 96.0
	draw_rect(Rect2(Vector2(x - 16, y - 26), Vector2(492, 250)), Color(0, 0.02, 0.05, 0.55))
	_text(Vector2(x, y - 6), "◆ DOCKED — CONTRACT BOARD     CR %d   RANK %d" %
		[GameState.credits, GameState.rank + 1], 16, COL_OK)
	y += 22
	if GameState.active.is_empty():
		for i in range(GameState.offers.size()):
			var c: Dictionary = GameState.offers[i]
			var bl: String = GameState.BODY_LABEL.get(c.body, c.body)
			_text(Vector2(x, y), "[%d] %-7s  %-18s @ %-11s  +%d cr" %
				[i + 1, c.type.to_upper(), c.name, bl, c.reward], 14, COL_MAIN)
			y += 19
	else:
		_text(Vector2(x, y), "Active: %s — fly out and complete it." %
			GameState.active.name, 14, COL_DIM)
		y += 19
	y += 8
	_text(Vector2(x, y), "UPGRADES", 14, COL_DIM)
	y += 18
	var keys := {"weapon": 4, "shield": 5, "drive": 6, "scan": 7}
	for id in GameState.UPGRADE_IDS:
		var lv: int = GameState.upgrades[id]
		var cost := GameState.upgrade_cost(id)
		var can := GameState.credits >= cost
		_text(Vector2(x, y), "[%d] %-10s Lv%d   %d cr" %
			[keys[id], GameState.UPGRADE_LABEL[id], lv, cost], 14, COL_OK if can else COL_DIM)
		y += 18
	# Discovery log.
	if not GameState.discoveries.is_empty():
		y += 6
		_text(Vector2(x, y), "DISCOVERIES: %d" % GameState.discoveries.size(), 13, COL_DIM)


func _draw_messages(sz: Vector2) -> void:
	var c := sz * 0.5
	if not ship.alive:
		_text_centered(Vector2(c.x, c.y - 60), "SHIP DESTROYED", 28, COL_WARN)
		_text_centered(Vector2(c.x, c.y - 32), "respawning…  [R] to skip", 15, COL_DIM)
	elif _msg_until > 0.0 and _msg != "":
		_text_centered(Vector2(c.x, c.y - 80), _msg, 20, COL_MAIN)


func _draw_help(sz: Vector2) -> void:
	var lines := [
		"MOUSE        pitch / yaw        (click to capture, ESC to release)",
		"CTRL+MOUSE   free-look around the ship (releases back to chase)",
		"Q / E        roll",
		"A / D        hard yaw",
		"W / S        throttle up / down       X  cut throttle",
		"SHIFT        boost                    SPACE  retro-brake",
		"G (in space) SPACE DRIVE — high-velocity cruise to the moon",
		"LMB          fire cannons",
		"T            flight assist <-> drift (Newtonian)",
		"Y            invert mouse pitch",
		"V            cockpit (first person) <-> chase view",
		"M            holographic planet map (in cockpit)",
		"SPACE (low)  VTOL vertical thruster — vertical take-off & landing",
		"F            land + stop, then F to walk (first person); F at ship to board",
		"R            respawn when destroyed",
		"",
		"Destroy all drones, then climb to the orbital beacon.",
		"Air density fades with altitude — past ~%d m you are in vacuum." % int(planet.cfg.atmo_height),
	]
	var w := 640.0
	var h := lines.size() * 22.0 + 40.0
	var tl := (sz - Vector2(w, h)) * 0.5
	draw_rect(Rect2(tl, Vector2(w, h)), Color(0.02, 0.05, 0.09, 0.88))
	draw_rect(Rect2(tl, Vector2(w, h)), COL_DIM, false, 1.0)
	for i in range(lines.size()):
		_text(tl + Vector2(24, 32 + i * 22.0), lines[i], 14, COL_MAIN)


func _diamond(s: Vector2, r: float, col: Color, width: float) -> void:
	var pts := PackedVector2Array([
		s + Vector2(0, -r), s + Vector2(r, 0), s + Vector2(0, r), s + Vector2(-r, 0), s + Vector2(0, -r),
	])
	draw_polyline(pts, col, width, true)


func _text(pos: Vector2, txt: String, fsize: int, col: Color) -> void:
	draw_string(_font, pos, txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, col)


func _text_centered(pos: Vector2, txt: String, fsize: int, col: Color) -> void:
	var w := _font.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize).x
	draw_string(_font, pos - Vector2(w * 0.5, 0), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, col)
