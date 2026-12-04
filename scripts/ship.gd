class_name Ship
extends Node3D
## A drivable ship. One player at a time can take the helm (F while looking at
## the ship). The host runs the ship's movement from the driver's inputs, and
## the MultiplayerSynchronizer sends its position, heading and driver to
## everyone. The bow points along local +Z.
##
## Players stand on an AnimatableBody3D built from the model's meshes, so they
## ride along on the deck while the ship moves.
##
## Guns: the three main turrets are cut out of the model at load time (see
## TurretSplitter) and follow `aim_point`, which the driver sets from where the
## chase camera looks. aim_point is synced, so every peer turns its own copy of
## the turrets the same way. The driver also sees a gun HUD (GunHud).

## Main turrets, in ship-local metres (bow is +Z). Boxes were measured from
## top and side renders of the model; see TurretSplitter for how they're used.
const TURRET_SPECS := [
	{
		"name": "Turret1", "facing": 1.0,
		"pivot": Vector3(0, 6.0, 55.5), "trunnion": Vector3(0, 7.9, 61.8),
		"housing": AABB(Vector3(-6.6, 5.7, 48.8), Vector3(13.2, 4.3, 15.8)),
		"barrels": AABB(Vector3(-3.6, 7.0, 61.0), Vector3(7.2, 1.9, 23.0)),
	},
	{
		"name": "Turret2", "facing": 1.0,
		"pivot": Vector3(0, 7.9, 36.0), "trunnion": Vector3(0, 10.5, 43.3),
		"housing": AABB(Vector3(-6.6, 7.9, 28.0), Vector3(13.2, 4.7, 16.0)),
		"barrels": AABB(Vector3(-3.6, 9.6, 42.5), Vector3(7.2, 1.8, 22.5)),
	},
	{
		"name": "Turret3", "facing": -1.0,
		"pivot": Vector3(0, 6.4, -56.7), "trunnion": Vector3(0, 8.1, -62.6),
		"housing": AABB(Vector3(-6.6, 6.4, -65.9), Vector3(13.2, 3.9, 15.7)),
		"barrels": AABB(Vector3(-3.6, 7.3, -88.0), Vector3(7.2, 1.7, 26.0)),
	},
]

@export var max_forward_speed := 20.0  ## m/s (about 39 knots)
@export var max_reverse_speed := 6.0
@export var acceleration := 2.5  ## m/s² while the throttle is held
@export var coast_deceleration := 1.0  ## m/s² when the throttle is released
@export var max_turn_rate := 6.0  ## degrees per second at full turning speed
@export var full_turn_speed := 8.0  ## m/s; turning is weaker below this speed
## Rudder angle shown on the HUD at full steer (the rudder snaps over instantly).
@export var max_rudder_deg := 35.0
## The ship can't go farther than this from where it started (keeps it in the water).
@export var max_distance := 800.0

@export_group("Chase camera")
@export var camera_distance := 260.0
@export var camera_height := 70.0
@export var mouse_sensitivity := 0.003
## How far the aim (camera) can tilt down and up, in degrees.
@export var min_aim_pitch := -25.0
@export var max_aim_pitch := 4.0
## Mouse-wheel zoom range, as a multiple of the camera distance and height.
@export var min_camera_zoom := 0.25
@export var max_camera_zoom := 2.5

## Helm doors (ship-local floor point, outward direction, and whether the
## model needs a door built there): the two watertight doors on the platform
## under the bridge, and a hull door on the main deck at the after end of the
## rear superstructure (starboard). Players take or leave the helm there.
const HELM_DOORS := [
	[Vector3(-2.45, 16.66, 4.25), Vector3(-1, 0, 0), false],
	[Vector3(2.45, 16.66, 4.25), Vector3(1, 0, 0), false],
	[Vector3(6.85, 5.49, -40.5), Vector3(0.8713, 0, -0.4907), true],
]
## How close (metres) a player's feet must be to a helm door to use it.
const HELM_DOOR_REACH := 1.6

## Peer id of the player at the helm, 0 if nobody. Set by the host, synced.
var driver_id := 0
## m/s, negative astern. Set by the host, synced (for the driver's HUD).
var speed := 0.0
## Rudder angle in degrees, positive to port (turning left). Set by the host, synced.
var rudder_deg := 0.0
## Per ladder index: its ladder_info, worked out the first time it's needed.
var _ladder_infos: Dictionary = {}
## World point the guns aim at while someone drives. Set by the host, synced.
var aim_point := Vector3.ZERO
var turrets: Array[ShipTurret] = []

var _throttle := 0.0
var _steer := 0.0
var _start_position: Vector3
var _camera: Camera3D
var _camera_yaw := 0.0
var _camera_pitch := 0.0
var _camera_zoom := 1.0
var _camera_zoom_target := 1.0
var _hud: CanvasLayer


func _ready() -> void:
	add_to_group("ship")
	_start_position = global_position
	var pieces := TurretSplitter.split(self, TURRET_SPECS)
	_build_collision()  # Before the turrets are added: they get their own.
	for i in TURRET_SPECS.size():
		var spec: Dictionary = TURRET_SPECS[i]
		var turret := ShipTurret.new()
		turret.name = spec.name
		turret.position = spec.pivot
		add_child(turret)
		turret.setup(pieces[i].housing, pieces[i].barrels, spec.trunnion - spec.pivot, spec.facing)
		turrets.append(turret)

	for door: Array in HELM_DOORS:
		var sign := Label3D.new()
		sign.name = "HelmSign"
		sign.text = "HELM"
		sign.font_size = 48
		sign.pixel_size = 0.006
		sign.outline_size = 12
		sign.billboard = BaseMaterial3D.BILLBOARD_FIXED_Y
		sign.modulate = Color(1.0, 0.85, 0.3)
		sign.position = door[0] + door[1] * 0.3 + Vector3.UP * 2.1
		add_child(sign)
		if door[2]:
			_build_hull_door(door[0], door[1])

	_camera = Camera3D.new()
	_camera.name = "ChaseCamera"
	_camera.top_level = true
	_camera.far = 40000.0
	add_child(_camera)

	_hud = CanvasLayer.new()
	_hud.name = "GunHudLayer"
	_hud.visible = false
	add_child(_hud)
	var gun_hud := GunHud.new()
	gun_hud.ship = self
	gun_hud.camera = _camera
	_hud.add_child(gun_hud)


## The imported model has no collision. Put a triangle-mesh shape for every mesh
## on one moving body, so players can stand on the deck and are carried along.
## Takes about 1 s for the battleship's 275 meshes.
func _build_collision() -> void:
	var body := AnimatableBody3D.new()
	body.name = "ShipBody"
	body.sync_to_physics = false  # Moved from _physics_process.
	body.set_meta("ship", self)
	add_child(body)
	var to_local := global_transform.affine_inverse()
	for mesh_instance: MeshInstance3D in find_children("*", "MeshInstance3D", true, false):
		if mesh_instance.mesh == null:
			continue
		var shape := CollisionShape3D.new()
		shape.shape = mesh_instance.mesh.create_trimesh_shape()
		shape.transform = to_local * mesh_instance.global_transform
		body.add_child(shape)


func _physics_process(delta: float) -> void:
	for turret in turrets:
		turret.update_aim(aim_point, driver_id != 0, delta)
	if not multiplayer.is_server():
		return  # Clients get the ship's position from the synchronizer.
	if driver_id == 0:
		_throttle = 0.0
		_steer = 0.0

	rudder_deg = _steer * max_rudder_deg  # Only for the HUD.

	var target := _throttle * (max_forward_speed if _throttle > 0.0 else max_reverse_speed)
	var rate := acceleration if not is_zero_approx(_throttle) else coast_deceleration
	speed = move_toward(speed, target, rate * delta)

	# Like a car: steering does more the faster you go, and flips in reverse.
	var turn_factor := clampf(absf(speed) / full_turn_speed, 0.0, 1.0) * signf(speed)
	rotate_y(deg_to_rad(_steer * max_turn_rate * turn_factor) * delta)

	var next := global_position + global_basis.z * speed * delta
	var offset := Vector2(next.x - _start_position.x, next.z - _start_position.z)
	if offset.length() > max_distance:
		offset = offset.limit_length(max_distance)
		next = Vector3(_start_position.x + offset.x, next.y, _start_position.z + offset.y)
		speed = 0.0
	global_position = next


func _process(delta: float) -> void:
	_hud.visible = _camera.current
	if _camera.current:
		# Third person, looking where you aim: the camera sits behind and above
		# the ship along the aim direction, so the screen centre is the aim.
		_camera_zoom = lerpf(_camera_zoom, _camera_zoom_target, 1.0 - exp(-10.0 * delta))
		var look := Vector3(sin(_camera_yaw), 0.0, cos(_camera_yaw))
		_camera.global_position = global_position - look * camera_distance * _camera_zoom \
				+ Vector3.UP * camera_height * _camera_zoom
		_camera.global_rotation = Vector3(_camera_pitch, _camera_yaw + PI, 0.0)


## Local driver only: switch to the chase camera, looking where the bow points.
func activate_camera() -> void:
	_camera_yaw = global_rotation.y
	_camera_pitch = deg_to_rad(-6.0)
	_camera.make_current()


## Local driver only: aim (and orbit the camera) with the mouse. The aim
## direction is in world space, so it stays put while the ship turns.
func orbit_camera(relative: Vector2) -> void:
	_camera_yaw -= relative.x * mouse_sensitivity
	_camera_pitch = clampf(_camera_pitch - relative.y * mouse_sensitivity,
			deg_to_rad(min_aim_pitch), deg_to_rad(max_aim_pitch))


## Local driver only: the sea point under the screen centre, out to the guns'
## maximum range.
func local_aim_point() -> Vector3:
	var origin := _camera.global_position
	var direction := -_camera.global_basis.z
	var flat := Vector2(direction.x, direction.z).normalized()
	var max_distance_from_ship := ShipTurret.max_range()
	var distance := max_distance_from_ship
	if direction.y < -0.0001:
		var hit := origin + direction * (-origin.y / direction.y)
		distance = minf(Vector2(hit.x - global_position.x, hit.z - global_position.z).length(), max_distance_from_ship)
		# Don't aim behind the ship when looking down steeply past it.
		var ahead := Vector2(hit.x - global_position.x, hit.z - global_position.z).dot(flat)
		if ahead < 0.0:
			distance = 0.0
	return Vector3(global_position.x + flat.x * distance, 0.0, global_position.z + flat.y * distance)


## Local driver only: one mouse-wheel step of zoom (out = farther away).
func zoom_camera(zoom_out: bool) -> void:
	var factor := 1.15 if zoom_out else 1.0 / 1.15
	_camera_zoom_target = clampf(_camera_zoom_target * factor, min_camera_zoom, max_camera_zoom)


@rpc("any_peer", "call_local", "reliable")
func request_drive() -> void:
	if multiplayer.is_server() and driver_id == 0:
		driver_id = _sender_id()


@rpc("any_peer", "call_local", "reliable")
func request_leave() -> void:
	if multiplayer.is_server() and driver_id == _sender_id():
		driver_id = 0


## Sent by the driver every physics frame. throttle: -1 reverse .. 1 ahead,
## steer: -1 right .. 1 left, aim: world point for the guns.
@rpc("any_peer", "call_local", "unreliable_ordered")
func set_drive_input(throttle: float, steer: float, aim: Vector3) -> void:
	if multiplayer.is_server() and driver_id == _sender_id():
		_throttle = clampf(throttle, -1.0, 1.0)
		_steer = clampf(steer, -1.0, 1.0)
		aim_point = aim


## A watertight door set against the superstructure wall: frame, rounded-off
## steel door, dogging levers and a handwheel. Visual only; the wall is behind it.
func _build_hull_door(floor_point: Vector3, out: Vector3) -> void:
	var door := Node3D.new()
	door.name = "HullDoor"
	add_child(door)
	# Local axes: z out of the wall, x along it, y up.
	var z := out.normalized()
	var x := Vector3.UP.cross(z).normalized()
	door.transform = Transform3D(Basis(x, Vector3.UP, z), floor_point)

	var frame_mat := StandardMaterial3D.new()
	frame_mat.albedo_color = Color(0.3, 0.32, 0.34)
	frame_mat.metallic = 0.6
	frame_mat.roughness = 0.6
	var door_mat := StandardMaterial3D.new()
	door_mat.albedo_color = Color(0.55, 0.57, 0.6)
	door_mat.metallic = 0.5
	door_mat.roughness = 0.5
	var dark := StandardMaterial3D.new()
	dark.albedo_color = Color(0.12, 0.12, 0.13)
	dark.metallic = 0.8
	dark.roughness = 0.4

	var width := 0.95
	var height := 1.9
	var sill := 0.25
	# Frame around the opening, standing slightly proud of the wall.
	_add_door_box(door, Vector3(0, sill + height + 0.08, 0.06), Vector3(width + 0.3, 0.16, 0.12), frame_mat)
	_add_door_box(door, Vector3(0, sill * 0.5, 0.06), Vector3(width + 0.3, sill, 0.12), frame_mat)
	for side: float in [-1.0, 1.0]:
		_add_door_box(door, Vector3(side * (width * 0.5 + 0.075), sill + height * 0.5, 0.06), Vector3(0.15, height, 0.12), frame_mat)
	# The door itself, with a raised panel for the rounded look.
	_add_door_box(door, Vector3(0, sill + height * 0.5, 0.1), Vector3(width, height, 0.06), door_mat)
	_add_door_box(door, Vector3(0, sill + height * 0.5, 0.14), Vector3(width - 0.2, height - 0.3, 0.03), door_mat)
	# Hinges on one side, dogging levers on the other.
	for y: float in [0.45, 1.75]:
		_add_door_box(door, Vector3(-width * 0.5 + 0.02, sill + y, 0.15), Vector3(0.1, 0.18, 0.06), dark)
	for y: float in [0.3, 1.0, 1.7]:
		_add_door_box(door, Vector3(width * 0.5 - 0.1, sill + y, 0.17), Vector3(0.16, 0.04, 0.04), dark)
	# Handwheel in the middle.
	var wheel := MeshInstance3D.new()
	var torus := TorusMesh.new()
	torus.inner_radius = 0.13
	torus.outer_radius = 0.16
	wheel.mesh = torus
	wheel.material_override = dark
	wheel.position = Vector3(0, sill + 1.05, 0.2)
	wheel.rotation.x = PI * 0.5
	door.add_child(wheel)
	_add_door_box(door, Vector3(0, sill + 1.05, 0.18), Vector3(0.05, 0.05, 0.06), dark)


func _add_door_box(parent: Node3D, at: Vector3, size: Vector3, material: Material) -> void:
	var mesh := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = size
	mesh.mesh = box
	mesh.material_override = material
	mesh.position = at
	parent.add_child(mesh)


## Index of the helm door whose floor point is within reach of `feet` (world
## space), or -1.
func helm_door_near(feet: Vector3) -> int:
	var local := global_transform.affine_inverse() * feet
	for i in HELM_DOORS.size():
		var door: Vector3 = HELM_DOORS[i][0]
		if Vector2(local.x - door.x, local.z - door.z).length() <= HELM_DOOR_REACH \
				and absf(local.y - door.y) < 1.0:
			return i
	return -1


## World position just outside helm door `i`, where someone leaving the helm stands.
func helm_door_exit(i: int) -> Vector3:
	var door: Vector3 = HELM_DOORS[i][0]
	var out: Vector3 = HELM_DOORS[i][1]
	return global_transform * (door + out * 0.7 + Vector3.UP * 0.05)


## World position just inside helm door `i` (where the driver is kept, hidden).
func helm_door_inside(i: int) -> Vector3:
	var door: Vector3 = HELM_DOORS[i][0]
	var out: Vector3 = HELM_DOORS[i][1]
	return global_transform * (door - out * 0.4)


## Index of the ladder whose climbing space contains `feet` (world space), or -1.
func ladder_near(feet: Vector3) -> int:
	var local := global_transform.affine_inverse() * feet
	for i in ShipLadders.DATA.size():
		var info := ladder_info(i)
		if local.y < info.lowest or local.y > float(info.top) + 0.9:
			continue
		var d: Vector3 = local - ladder_point(info, local.y)
		if absf(d.dot(info.along)) > 0.45:
			continue
		var side: float = d.dot(info.out)
		if side < -1.0 or side > 0.9:  # -1: reach it from the deck at its top.
			continue
		return i
	return -1


## Ladder `i` in ship-local space: kind ("ladder" or "stairs"), bottom_point
## and top_point (on the rung or tread line at the lowest and highest one),
## along (rung direction), out (toward the side the climber stands on: for
## stairs, the foot of the stairs), bottom and top (rung heights) and lowest
## (how low your feet can be to grab it: well below the bottom rung for
## ladders that go down to the water, so swimmers can reach them).
func ladder_info(i: int) -> Dictionary:
	if _ladder_infos.has(i):
		return _ladder_infos[i]
	var entry: Array = ShipLadders.DATA[i]
	var along := Vector3(1, 0, 0) if entry[4] == "x" else Vector3(0, 0, 1)
	var bottom: float = entry[5]
	var top: float = entry[6]
	var kind: String = entry[7] if entry.size() > 7 else "ladder"
	var info := {
		"kind": kind,
		"bottom_point": Vector3(entry[0], bottom, entry[1]),
		"top_point": Vector3(entry[2], top, entry[3]),
		"along": along,
		"bottom": bottom,
		"top": top,
		"lowest": bottom - (3.0 if bottom < 2.0 else 0.6),
	}
	if kind == "stairs":
		var run: Vector3 = info.top_point - info.bottom_point
		info.out = -Vector3(run.x, 0.0, run.z).normalized()
	else:
		info.out = _ladder_out_side(info)
	_ladder_infos[i] = info
	return info


## The point on ladder `info`'s rung line at height y (ship-local). Ladders can
## lean, so x and z follow the rungs from bottom to top.
func ladder_point(info: Dictionary, y: float) -> Vector3:
	var t := clampf(inverse_lerp(info.bottom, info.top, y), 0.0, 1.0)
	var p: Vector3 = (info.bottom_point as Vector3).lerp(info.top_point, t)
	return Vector3(p.x, y, p.z)


## Which side of a ladder is open: rays between two rungs go both ways, and
## the wall is on the side that's hit sooner.
func _ladder_out_side(info: Dictionary) -> Vector3:
	var across := (info.along as Vector3).cross(Vector3.UP).normalized()
	var space := get_world_3d().direct_space_state
	var middle := ladder_point(info, float(info.bottom) + 0.14)
	var distance := {}
	for side: float in [1.0, -1.0]:
		var from := global_transform * middle
		var to := global_transform * (middle + across * side * 1.5)
		var query := PhysicsRayQueryParameters3D.create(from, to)
		query.hit_back_faces = false
		var hit := space.intersect_ray(query)
		distance[side] = from.distance_to(hit.position) if hit else 99.0
	return across if distance[1.0] >= distance[-1.0] else -across


## Host only: free the helm if the driver disconnects.
func release_driver(peer_id: int) -> void:
	if driver_id == peer_id:
		driver_id = 0


func _sender_id() -> int:
	var sender := multiplayer.get_remote_sender_id()
	return sender if sender != 0 else multiplayer.get_unique_id()
