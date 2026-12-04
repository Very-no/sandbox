class_name GunHud
extends Control
## Gun-aiming overlay shown to the ship's driver:
## - a reticle at the screen centre (where the guns are told to aim) with the range,
## - a numbered marker where each turret's shells would land right now,
## - a "main battery" panel with a top-down ship showing each turret's current
##   and wanted direction, colour-coded: green on target, amber turning, red
##   blocked (the aim is behind the superstructure for that turret).

const ON_TARGET := Color(0.35, 1.0, 0.45)
const TURNING := Color(1.0, 0.75, 0.2)
const BLOCKED := Color(1.0, 0.3, 0.25)
const TEXT := Color(0.92, 0.96, 1.0)
const DIM := Color(0.92, 0.96, 1.0, 0.45)
const PANEL_BG := Color(0.04, 0.07, 0.1, 0.72)
const PANEL_SIZE := Vector2(250, 340)

var ship: Ship
var camera: Camera3D


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func _process(_delta: float) -> void:
	# Fill the screen (anchors alone left this at zero size under a CanvasLayer).
	size = get_viewport_rect().size
	queue_redraw()


func _draw() -> void:
	if ship == null or camera == null or not camera.current or size.x < 64.0 or size.y < 64.0:
		return
	var font := ThemeDB.fallback_font
	_draw_reticle(font)
	_draw_impact_markers(font)
	_draw_panel(font)
	_draw_helm(font)


func _draw_reticle(font: Font) -> void:
	var c := size * 0.5
	var r := 22.0
	draw_arc(c, r, 0.0, TAU, 48, Color(0, 0, 0, 0.5), 4.0, true)
	draw_arc(c, r, 0.0, TAU, 48, TEXT, 2.0, true)
	for dir in [Vector2.LEFT, Vector2.RIGHT, Vector2.UP, Vector2.DOWN]:
		draw_line(c + dir * (r + 4.0), c + dir * (r + 16.0), TEXT, 2.0, true)
	draw_circle(c, 2.0, TEXT)
	var distance := Vector2(ship.aim_point.x - ship.global_position.x, ship.aim_point.z - ship.global_position.z).length()
	_text(font, c + Vector2(0, r + 38.0), "RANGE  %.1f km" % (distance / 1000.0), 16, TEXT, true)


func _draw_impact_markers(font: Font) -> void:
	for i in ship.turrets.size():
		var turret := ship.turrets[i]
		var point := turret.impact_point()
		if camera.is_position_behind(point):
			continue
		var p := camera.unproject_position(point)
		if not Rect2(Vector2.ZERO, size).grow(-8.0).has_point(p):
			continue
		var color := _status_color(turret)
		var s := 9.0
		var diamond := PackedVector2Array([p + Vector2(0, -s), p + Vector2(s, 0), p + Vector2(0, s), p + Vector2(-s, 0), p + Vector2(0, -s)])
		draw_polyline(diamond, Color(0, 0, 0, 0.6), 4.0, true)
		draw_polyline(diamond, color, 2.0, true)
		_text(font, p + Vector2(0, -14), str(i + 1), 14, color, true)


func _draw_panel(font: Font) -> void:
	var origin := size - PANEL_SIZE - Vector2(24, 24)
	draw_rect(Rect2(origin, PANEL_SIZE), PANEL_BG)
	draw_rect(Rect2(origin, PANEL_SIZE), Color(1, 1, 1, 0.15), false, 1.0)
	_text(font, origin + Vector2(PANEL_SIZE.x * 0.5, 24), "MAIN BATTERY", 16, TEXT, true)

	# Top-down ship, bow up. Ship-local metres -> panel pixels.
	var centre := origin + Vector2(PANEL_SIZE.x * 0.5, 150)
	var scale_px := 0.82  # Pixels per metre.
	var hull := PackedVector2Array()
	for p in [Vector2(0, 125), Vector2(10, 70), Vector2(15, 0), Vector2(14, -95), Vector2(9, -125),
			Vector2(-9, -125), Vector2(-14, -95), Vector2(-15, 0), Vector2(-10, 70), Vector2(0, 125)]:
		hull.append(_to_panel(centre, Vector3(p.x, 0, p.y), scale_px))
	draw_colored_polygon(hull, Color(0.55, 0.62, 0.7, 0.25))
	draw_polyline(hull, Color(0.75, 0.82, 0.9, 0.8), 1.5, true)

	# Direction to the aim point, from the ship's middle.
	var to_aim := ship.global_transform.affine_inverse() * ship.aim_point
	var aim_dir := Vector2(to_aim.x, to_aim.z).normalized()
	draw_line(centre, centre + Vector2(-aim_dir.x, -aim_dir.y) * 130.0, Color(1, 1, 1, 0.25), 1.0, true)

	for i in ship.turrets.size():
		var turret := ship.turrets[i]
		var at := _to_panel(centre, turret.position, scale_px)
		var color := _status_color(turret)
		var wanted := turret.target_ship_bearing()
		var current := turret.ship_bearing()
		draw_line(at, at + _bearing_vector(wanted) * 34.0, DIM, 1.5, true)
		draw_line(at, at + _bearing_vector(current) * 30.0, color, 4.0, true)
		draw_circle(at, 9.0, Color(0.1, 0.12, 0.15))
		draw_arc(at, 9.0, 0.0, TAU, 24, color, 2.0, true)
		_text(font, at + Vector2(0, 5), str(i + 1), 13, TEXT, true)

	# One status line per turret.
	var y := origin.y + PANEL_SIZE.y - 66.0
	for i in ship.turrets.size():
		var turret := ship.turrets[i]
		var status := "BLOCKED" if turret.blocked else ("ON TARGET" if turret.on_target() else "TRAINING")
		var line := "%d   %-9s  %4.0f°  +%4.1f°" % [i + 1, status, rad_to_deg(turret.ship_bearing()), rad_to_deg(turret.elevation)]
		_text(font, Vector2(origin.x + 16, y), line, 13, _status_color(turret), false)
		y += 20.0


## Bottom-left: speed, rudder and heading, so the driver can see the slow swing.
func _draw_helm(font: Font) -> void:
	var knots := ship.speed * 1.94384
	var rudder := ship.rudder_deg
	var side := "MIDSHIPS" if absf(rudder) < 0.5 else ("%.0f° PORT" % rudder if rudder > 0.0 else "%.0f° STBD" % -rudder)
	# Bow is +Z; heading measured clockwise from world -Z (north).
	var bow := ship.global_basis.z
	var heading := fposmod(rad_to_deg(atan2(bow.x, -bow.z)), 360.0)
	var origin := Vector2(24, size.y - 96)
	draw_rect(Rect2(origin - Vector2(0, 26), Vector2(300, 80)), PANEL_BG)
	_text(font, origin, "SPEED    %4.1f kn" % knots, 16, TEXT, false)
	_text(font, origin + Vector2(0, 22), "RUDDER   %s" % side, 16, TURNING if absf(rudder) >= 0.5 else TEXT, false)
	_text(font, origin + Vector2(0, 44), "HEADING  %03.0f°" % heading, 16, TEXT, false)
	# Rudder bar: centre mark, fill toward the side it's put over.
	var bar := Rect2(origin + Vector2(170, 12), Vector2(110, 8))
	draw_rect(bar, Color(1, 1, 1, 0.12))
	var mid := bar.position.x + bar.size.x * 0.5
	var fill := -rudder / ship.max_rudder_deg * bar.size.x * 0.5  # Port drawn left.
	draw_rect(Rect2(Vector2(minf(mid, mid + fill), bar.position.y), Vector2(absf(fill), bar.size.y)), TURNING)
	draw_line(Vector2(mid, bar.position.y - 3), Vector2(mid, bar.end.y + 3), TEXT, 1.0)


## Ship-local position to panel pixels (bow up, the ship's +X side on the left).
func _to_panel(centre: Vector2, local: Vector3, scale_px: float) -> Vector2:
	return centre + Vector2(-local.x, -local.z) * scale_px


## Unit vector on the panel for a ship-relative bearing (0 = bow, + toward +X).
func _bearing_vector(bearing: float) -> Vector2:
	return Vector2(-sin(bearing), -cos(bearing))


func _status_color(turret: ShipTurret) -> Color:
	if turret.blocked:
		return BLOCKED
	return ON_TARGET if turret.on_target() else TURNING


func _text(font: Font, pos: Vector2, text: String, font_size: int, color: Color, centred: bool) -> void:
	var width := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	var at := pos - Vector2(width * 0.5, 0) if centred else pos
	draw_string_outline(font, at, text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, 4, Color(0, 0, 0, 0.8))
	draw_string(font, at, text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, color)
