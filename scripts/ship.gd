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

## Peer id of the player at the helm, 0 if nobody. Set by the host, synced.
var driver_id := 0
var speed := 0.0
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


## Host only: free the helm if the driver disconnects.
func release_driver(peer_id: int) -> void:
	if driver_id == peer_id:
		driver_id = 0


func _sender_id() -> int:
	var sender := multiplayer.get_remote_sender_id()
	return sender if sender != 0 else multiplayer.get_unique_id()
