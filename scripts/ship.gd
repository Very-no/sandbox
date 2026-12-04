class_name Ship
extends Node3D
## A drivable ship. One player at a time can take the helm (F while looking at
## the ship). The host runs the ship's movement from the driver's inputs, and
## the MultiplayerSynchronizer sends its position, heading and driver to
## everyone. The bow points along local +Z.
##
## Players stand on an AnimatableBody3D built from the model's meshes, so they
## ride along on the deck while the ship moves.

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
@export var camera_look_height := 15.0
@export var mouse_sensitivity := 0.003
## Mouse-wheel zoom range, as a multiple of the camera distance and height.
@export var min_camera_zoom := 0.25
@export var max_camera_zoom := 2.5

## Peer id of the player at the helm, 0 if nobody. Set by the host, synced.
var driver_id := 0
var speed := 0.0

var _throttle := 0.0
var _steer := 0.0
var _start_position: Vector3
var _camera: Camera3D
var _camera_yaw := 0.0
var _camera_pitch := 0.0
var _camera_zoom := 1.0
var _camera_zoom_target := 1.0


func _ready() -> void:
	add_to_group("ship")
	_start_position = global_position
	_build_collision()
	_camera = Camera3D.new()
	_camera.name = "ChaseCamera"
	_camera.top_level = true
	_camera.far = 4000.0
	add_child(_camera)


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
	if _camera.current:
		_camera_zoom = lerpf(_camera_zoom, _camera_zoom_target, 1.0 - exp(-10.0 * delta))
		var orbit := Basis(Vector3.UP, _camera_yaw) * Basis(Vector3.RIGHT, _camera_pitch)
		var offset := Vector3(0.0, camera_height, -camera_distance) * _camera_zoom
		var behind := global_basis * (orbit * offset)
		_camera.global_position = global_position + behind
		_camera.look_at(global_position + Vector3.UP * camera_look_height)


## Local driver only: switch to the chase camera.
func activate_camera() -> void:
	_camera_yaw = 0.0
	_camera_pitch = 0.0
	_camera.make_current()


## Local driver only: orbit the chase camera with the mouse.
func orbit_camera(relative: Vector2) -> void:
	_camera_yaw -= relative.x * mouse_sensitivity
	_camera_pitch = clampf(_camera_pitch + relative.y * mouse_sensitivity, deg_to_rad(-20.0), deg_to_rad(35.0))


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
## steer: -1 right .. 1 left.
@rpc("any_peer", "call_local", "unreliable_ordered")
func set_drive_input(throttle: float, steer: float) -> void:
	if multiplayer.is_server() and driver_id == _sender_id():
		_throttle = clampf(throttle, -1.0, 1.0)
		_steer = clampf(steer, -1.0, 1.0)


## Host only: free the helm if the driver disconnects.
func release_driver(peer_id: int) -> void:
	if driver_id == peer_id:
		driver_id = 0


func _sender_id() -> int:
	var sender := multiplayer.get_remote_sender_id()
	return sender if sender != 0 else multiplayer.get_unique_id()
