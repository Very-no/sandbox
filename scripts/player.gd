extends CharacterBody3D
## Simple first-person controller: WASD to move, Shift to sprint, Space to jump,
## mouse to look. Esc frees the mouse; click to capture it again.
##
## Swimming: once your chest is under a WaterVolume's surface you swim instead.
## Move where you look (look down + W to dive), hold Space to rise, C to sink.
## Let go and you float back up with your head above water. Tap Space at the
## surface to leap out onto a ledge.
##
## Ships: look at a ship within range and press F to take the helm. The view
## switches to a chase camera; W/S is throttle, A/D steers like a car, the
## mouse orbits the camera, and F hands the helm back. You keep standing where
## you were and ride along with the ship.
##
## Multiplayer: the node is named after the owning peer id. Only the owner reads
## input and moves it; the MultiplayerSynchronizer sends its transform to others.

@export var walk_speed := 5.0
@export var sprint_speed := 8.0
@export var jump_velocity := 4.5
@export var mouse_sensitivity := 0.003
@export var acceleration := 12.0

@export_group("Swimming")
@export var swim_speed := 3.5
@export var swim_sprint_speed := 5.5
## How quickly you speed up or slow down in water (lower = more drag).
@export var swim_acceleration := 3.0
## Body origin sits this far below the surface when floating (eyes are at 1.6).
@export var float_depth := 1.3
## Upward speed of the leap out of the water at the surface.
@export var water_exit_velocity := 6.5

## Chest height above the body origin; swimming starts when it goes under.
const CHEST_HEIGHT := 1.1
## How far away you can be looking at a ship and still take its helm.
const INTERACT_RANGE := 60.0

var _water_exit_timer := 0.0
var _driving: Ship = null

@onready var camera_pivot: Node3D = $CameraPivot
@onready var camera: Camera3D = $CameraPivot/Camera3D
@onready var hud: CanvasLayer = $HUD
@onready var prompt: Label = $HUD/Prompt

var gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity")


func _enter_tree() -> void:
	set_multiplayer_authority(name.to_int())


func _ready() -> void:
	add_to_group("player")
	if not is_multiplayer_authority():
		# Other players: show their body, don't touch our camera or mouse.
		$MeshInstance3D.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		return
	$CameraPivot/Visor.hide()  # Only other players need to see which way we face.
	camera.make_current()
	hud.show()
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _unhandled_input(event: InputEvent) -> void:
	if not is_multiplayer_authority():
		return
	if _driving and event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		_driving.orbit_camera(event.relative)
	elif event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		rotate_y(-event.relative.x * mouse_sensitivity)
		camera_pivot.rotate_x(-event.relative.y * mouse_sensitivity)
		camera_pivot.rotation.x = clampf(camera_pivot.rotation.x, deg_to_rad(-89.0), deg_to_rad(89.0))
	elif event.is_action_pressed("ui_cancel"):
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	elif event is InputEventMouseButton and event.pressed:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _physics_process(delta: float) -> void:
	if not is_multiplayer_authority():
		return
	_update_ship_controls()
	if _driving:
		_walk(delta, false)  # Stand still on deck and ride along.
		return
	if _water_exit_timer > 0.0:
		_water_exit_timer -= delta  # Mid-leap out of the water: normal physics.
		_walk(delta)
		return
	var surface := _water_surface_at(global_position + Vector3.UP * CHEST_HEIGHT)
	if not is_nan(surface) and global_position.y + CHEST_HEIGHT < surface:
		_swim(delta, surface)
		return
	_walk(delta)


func _walk(delta: float, use_input := true) -> void:
	if not is_on_floor():
		velocity.y -= gravity * delta
	elif use_input and Input.is_action_just_pressed("jump"):
		velocity.y = jump_velocity

	var input := Vector2.ZERO
	if use_input:
		input = Input.get_vector("move_left", "move_right", "move_forward", "move_backward")
	var direction := (transform.basis * Vector3(input.x, 0.0, input.y)).normalized()
	var speed := sprint_speed if Input.is_action_pressed("sprint") else walk_speed
	var target := direction * speed
	var weight := clampf(acceleration * delta, 0.0, 1.0)
	velocity.x = lerpf(velocity.x, target.x, weight)
	velocity.z = lerpf(velocity.z, target.z, weight)

	move_and_slide()


func _swim(delta: float, surface: float) -> void:
	var rest_y := surface - float_depth
	var at_surface := global_position.y >= rest_y - 0.25

	if at_surface and Input.is_action_just_pressed("jump"):
		velocity.y = water_exit_velocity
		_water_exit_timer = 0.4
		move_and_slide()
		return

	# Swim where the camera points, so looking down and pressing W dives.
	var input := Input.get_vector("move_left", "move_right", "move_forward", "move_backward")
	var target := camera_pivot.global_basis * Vector3(input.x, 0.0, input.y)
	if target.length() > 1.0:
		target = target.normalized()
	var vertical := Input.get_action_strength("jump") - Input.get_action_strength("swim_down")
	var diving := target.y < -0.3  # Looking more than ~17 degrees down.
	target.y += vertical
	target *= swim_sprint_speed if Input.is_action_pressed("sprint") else swim_speed

	if is_zero_approx(vertical) and not diving:
		# Buoyancy eases you back up to floating depth.
		target.y = clampf((rest_y - global_position.y) * 2.0, -1.0, 2.0)
	elif at_surface and target.y > 0.0:
		target.y = 0.0  # Don't fly out of the water just by holding Space.

	velocity = velocity.lerp(target, clampf(swim_acceleration * delta, 0.0, 1.0))
	move_and_slide()


## Enter/leave the helm with F, send throttle and steering while driving, and
## keep the camera and on-screen prompt in step with who the host says drives.
func _update_ship_controls() -> void:
	var my_id := multiplayer.get_unique_id()
	var driving: Ship = null
	for ship: Ship in get_tree().get_nodes_in_group("ship"):
		if ship.driver_id == my_id:
			driving = ship
	if driving != _driving:
		_driving = driving
		if _driving:
			_driving.activate_camera()
		else:
			camera.make_current()
		$HUD/Crosshair.visible = _driving == null

	if _driving:
		prompt.text = "W/S  throttle    A/D  steer    Mouse  look around    F  leave the helm"
		var throttle := Input.get_axis("move_backward", "move_forward")
		var steer := Input.get_axis("move_right", "move_left")
		_driving.set_drive_input.rpc_id(1, throttle, steer)
		if Input.is_action_just_pressed("interact"):
			_driving.request_leave.rpc_id(1)
		return

	var target := _ship_in_view()
	if target == null:
		prompt.text = ""
	elif target.driver_id != 0:
		prompt.text = "Someone else is driving"
	else:
		prompt.text = "Press F to drive"
		if Input.is_action_just_pressed("interact"):
			target.request_drive.rpc_id(1)


## The ship under the crosshair within INTERACT_RANGE, or null.
func _ship_in_view() -> Ship:
	var from := camera.global_position
	var query := PhysicsRayQueryParameters3D.create(from, from - camera.global_basis.z * INTERACT_RANGE)
	query.exclude = [get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	if hit and hit.collider.has_meta("ship"):
		return hit.collider.get_meta("ship") as Ship
	return null


## Surface height of the water containing the point, or NAN if not in water.
func _water_surface_at(point: Vector3) -> float:
	for water: WaterVolume in get_tree().get_nodes_in_group("water"):
		# Check just below the surface too, so floating with the chest at the
		# surface still counts as in the water.
		var surface := water.surface_height()
		if water.contains_point(Vector3(point.x, minf(point.y, surface - 0.01), point.z)):
			return surface
	return NAN
