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
## Tallest ledge you walk straight up onto (stairs, deck lips, pool steps).
@export var max_step_height := 0.6

@export_group("Zoom")
## Field of view with no zoom, and how far the mouse wheel can zoom in.
@export var default_fov := 80.0
@export var min_fov := 15.0
@export var fov_per_wheel_step := 8.0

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
var _piloting_aircraft: Node3D = null
var _driving: Ship = null
var _target_fov := 80.0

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
	camera.fov = default_fov
	_target_fov = default_fov
	camera.make_current()
	hud.show()
	floor_snap_length = max_step_height  # Stay on the ground walking down steps.
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _process(delta: float) -> void:
	if is_multiplayer_authority():
		camera.fov = lerpf(camera.fov, _target_fov, 1.0 - exp(-12.0 * delta))


func _unhandled_input(event: InputEvent) -> void:
	if not is_multiplayer_authority() or _piloting_aircraft != null:
		return
	if event is InputEventMouseButton and event.pressed \
			and event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		# Mouse wheel zooms: the chase camera while driving, the eye camera on foot.
		var zoom_out: bool = event.button_index == MOUSE_BUTTON_WHEEL_DOWN
		if _driving:
			_driving.zoom_camera(zoom_out)
		else:
			var change := fov_per_wheel_step if zoom_out else -fov_per_wheel_step
			_target_fov = clampf(_target_fov + change, min_fov, default_fov)
		return
	if _driving and event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		_driving.orbit_camera(event.relative)
	elif event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		# Turn slower when zoomed in, so aiming stays precise.
		var sensitivity := mouse_sensitivity * camera.fov / default_fov
		rotate_y(-event.relative.x * sensitivity)
		camera_pivot.rotate_x(-event.relative.y * sensitivity)
		camera_pivot.rotation.x = clampf(camera_pivot.rotation.x, deg_to_rad(-89.0), deg_to_rad(89.0))
	elif event.is_action_pressed("ui_cancel"):
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	elif event is InputEventMouseButton and event.pressed:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _physics_process(delta: float) -> void:
	if not is_multiplayer_authority() or _piloting_aircraft != null:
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

	if use_input and is_on_floor() and _try_step_up(delta):
		return
	move_and_slide()


## CharacterBody3D can't climb ledges on its own. If this frame's walk is
## blocked, check for a ledge up to max_step_height: lift, move forward, drop
## back down, and if that lands on walkable floor, put the player there.
func _try_step_up(delta: float) -> bool:
	var horizontal := Vector3(velocity.x, 0.0, velocity.z) * delta
	if horizontal.length() < 0.001:
		return false
	var start := global_transform
	if not test_move(start, horizontal):
		return false  # Not blocked: walk normally.

	var collision := KinematicCollision3D.new()
	var raised := start
	var lift := Vector3.UP * max_step_height
	raised.origin += collision.get_travel() if test_move(start, lift, collision) else lift

	# Move at least a little forward so the feet end up over the step.
	var forward := horizontal.normalized() * maxf(horizontal.length(), 0.1)
	if test_move(raised, forward):
		return false  # Still blocked up there: it's a wall, not a step.
	var over := raised.translated(forward)
	if not test_move(over, Vector3.DOWN * (max_step_height + 0.05), collision):
		return false  # Nothing to stand on.
	var landing := over.origin + collision.get_travel()
	if landing.y - start.origin.y < 0.01:
		return false

	# The rounded capsule bottom first touches the step's front edge, so check
	# the step's top surface itself, just ahead of the feet, for walkable floor.
	var foot := over.origin + horizontal.normalized() * _capsule_radius()
	var query := PhysicsRayQueryParameters3D.create(foot, foot + Vector3.DOWN * (max_step_height + 0.1))
	query.exclude = [get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty() or hit.normal.angle_to(Vector3.UP) > floor_max_angle:
		return false  # Too steep, or no top to stand on.
	if hit.position.y - start.origin.y < 0.01 or hit.position.y - start.origin.y > max_step_height:
		return false
	global_position = landing
	velocity.y = 0.0
	return true


func _capsule_radius() -> float:
	return ($CollisionShape3D.shape as CapsuleShape3D).radius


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
		prompt.text = "W/S  throttle    A/D  steer    Mouse  aim guns    Wheel  zoom    F  leave the helm"
		var throttle := Input.get_axis("move_backward", "move_forward")
		var steer := Input.get_axis("move_right", "move_left")
		_driving.set_drive_input.rpc_id(1, throttle, steer, _driving.local_aim_point())
		if Input.is_action_just_pressed("interact"):
			_driving.request_leave.rpc_id(1)
		return

	var aircraft := _aircraft_in_view()
	if aircraft != null:
		if aircraft.pilot_id != 0:
			prompt.text = "Someone else is flying"
		else:
			prompt.text = "Press F to fly A6M2 Zero"
			if Input.is_action_just_pressed("interact"):
				aircraft.request_enter.rpc_id(1, my_id)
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


## The aircraft under the crosshair within INTERACT_RANGE, or null.
func _aircraft_in_view() -> Node:
	var from := camera.global_position
	var query := PhysicsRayQueryParameters3D.create(from, from - camera.global_basis.z * maxf(INTERACT_RANGE, 10.0))
	query.exclude = [get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	if hit and hit.collider.is_in_group("aircraft"):
		return hit.collider
	return null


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


## Called by an aircraft when this player enters or exits the cockpit.
func set_piloting_aircraft(aircraft: Node3D, piloting: bool) -> void:
	_piloting_aircraft = aircraft if piloting else null
	visible = not piloting
	$CollisionShape3D.disabled = piloting
	velocity = Vector3.ZERO
	if is_multiplayer_authority():
		hud.visible = not piloting
		if not piloting:
			$CameraPivot/Camera3D.make_current()
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
