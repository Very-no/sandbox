extends CharacterBody3D
## Simple first-person controller: WASD to move, Shift to sprint, Space to jump,
## mouse to look. Esc frees the mouse; click to capture it again.
##
## Swimming: once your chest is under a WaterVolume's surface you swim instead.
## Move where you look (look down + W to dive), hold Space to rise, C to sink.
## Let go and you float back up with your head above water. Tap Space at the
## surface to leap out onto a ledge.
##
## Ships: go to a helm door (signposted "HELM") and press F to take the helm.
## You go inside; the view switches to a chase camera, W/S is throttle, A/D
## puts the rudder over, the mouse aims, and F hands the helm back and puts you
## outside the same door.
##
## Ladders and the ship's steep stairs: walk into one to get on, W/S to climb
## (on stairs W goes the way you face), keep going at the top to step off,
## Space to let go. Walk to the top facing the drop and press W to go down.
##
## Size: the body is a 1.75 m tall, 0.44 m wide capsule so it fits the ship's
## narrow stairs. Ctrl crouches (1.1 m). Walking into an opening too low to
## stand in but big enough crouched (the ship's doorways) ducks automatically,
## and you stand back up once there's headroom.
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
## Metres per second up or down a ladder (Shift climbs faster).
@export var climb_speed := 2.0
## Body height while crouched, and walking speed as a fraction of normal.
@export var crouch_height := 1.1
@export var crouch_speed_factor := 0.5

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
## How far away you can be looking at an aircraft and still get in.
const INTERACT_RANGE := 60.0
## How close you must be to press the missile silo's launch button.
const LAUNCH_BUTTON_RANGE := 4.0
## How far in front of the rungs you hang while climbing.
const LADDER_STANDOFF := 0.38

var _water_exit_timer := 0.0
var _piloting_aircraft: Node3D = null
var _driving: Ship = null
## Which of the driven ship's helm doors we went in by (and come out of).
var _helm_door := -1
## Ladder being climbed: its ship and index, or null / -1.
var _ladder_ship: Ship = null
var _ladder_index := -1
var _ladder_cooldown := 0.0
var _crouching := false
var _duck_timer := 0.0  # Auto-duck keeps you down this much longer.
var _stand_height := 1.75
var _stand_eye := 1.6
var _eye_height := 1.6
var _target_fov := 80.0

@onready var camera_pivot: Node3D = $CameraPivot
@onready var camera: Camera3D = $CameraPivot/Camera3D
@onready var hotdog_gun: Node3D = $CameraPivot/HotdogGun
@onready var hud: CanvasLayer = $HUD
@onready var crosshair: Label = $HUD/Crosshair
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
	# Own copy of the capsule, since crouching changes its height.
	var collision := $CollisionShape3D as CollisionShape3D
	collision.shape = collision.shape.duplicate()
	_stand_height = (collision.shape as CapsuleShape3D).height
	_stand_eye = camera_pivot.position.y
	_eye_height = _stand_eye
	$CameraPivot/Visor.hide()  # Only other players need to see which way we face.
	camera.fov = default_fov
	_target_fov = default_fov
	camera.make_current()
	hud.show()
	floor_snap_length = max_step_height  # Stay on the ground walking down steps.
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _process(delta: float) -> void:
	_update_presence()
	hotdog_gun.visible = visible and _driving == null and _piloting_aircraft == null and _ladder_ship == null
	if is_multiplayer_authority():
		camera.fov = lerpf(camera.fov, _target_fov, 1.0 - exp(-12.0 * delta))
		var eye := _stand_eye - (_stand_height - crouch_height) if _crouching else _stand_eye
		_eye_height = lerpf(_eye_height, eye, 1.0 - exp(-14.0 * delta))
		camera_pivot.position.y = _eye_height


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
	elif event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_P:
		if _driving == null and _ladder_ship == null:
			var main_node := get_tree().current_scene
			if main_node != null and main_node.has_method("request_spawn_plane"):
				var spawn_pos := global_position + Vector3.UP * 14.0
				main_node.request_spawn_plane.rpc_id(1, multiplayer.get_unique_id(), spawn_pos, rotation.y)
				get_viewport().set_input_as_handled()
	elif event.is_action_pressed("ui_cancel"):
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	elif event is InputEventMouseButton and event.pressed:
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		elif event.button_index == MOUSE_BUTTON_LEFT and _driving == null and _ladder_ship == null:
			if hotdog_gun.try_fire(camera, self, multiplayer.get_unique_id()):
				_flash_crosshair_hit()


func _flash_crosshair_hit() -> void:
	crosshair.add_theme_color_override("font_color", Color(1.0, 0.25, 0.2, 1.0))
	var tw := crosshair.create_tween()
	tw.tween_interval(0.1)
	tw.tween_callback(func(): crosshair.add_theme_color_override("font_color", Color(1.0, 1.0, 1.0, 1.0)))


func _physics_process(delta: float) -> void:
	if not is_multiplayer_authority() or _piloting_aircraft != null:
		return
	_ladder_cooldown = maxf(_ladder_cooldown - delta, 0.0)
	_update_ship_controls()
	if _driving:
		# Inside the bridge: hidden, riding along just inside the door.
		global_position = _driving.helm_door_inside(maxi(_helm_door, 0))
		velocity = Vector3.ZERO
		return
	if _ladder_ship != null or _try_grab_ladder():
		_climb(delta)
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
	if use_input:
		_update_crouch(delta, direction)
	if _crouching:
		speed = walk_speed * crouch_speed_factor
	var target := direction * speed
	var weight := clampf(acceleration * delta, 0.0, 1.0)
	velocity.x = lerpf(velocity.x, target.x, weight)
	velocity.z = lerpf(velocity.z, target.z, weight)

	if use_input and is_on_floor() and _try_step_up(delta):
		return
	if use_input and is_on_floor() and _squeeze_through(delta):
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


## Start climbing if we walk into a ladder facing it, walk to its top facing
## the drop (to go down), or fall past one.
func _try_grab_ladder() -> bool:
	if _ladder_cooldown > 0.0:
		return false
	for ship: Ship in get_tree().get_nodes_in_group("ship"):
		var index := ship.ladder_near(global_position)
		if index < 0:
			continue
		var info := ship.ladder_info(index)
		var stairs: bool = info.kind == "stairs"
		var local := ship.global_transform.affine_inverse() * global_position
		var out_world: Vector3 = ship.global_basis * (info.out as Vector3)
		var side := (local - ship.ladder_point(info, local.y)).dot(info.out as Vector3)
		var facing := -global_basis.z
		var forward := Input.is_action_pressed("move_forward")
		# From the foot (in front of the rungs, or before the first step), facing it.
		var walking_in := forward and facing.dot(-out_world) > 0.5 and side > -0.3 				and local.y < float(info.top) + 0.2
		# Dropping past a ladder (not stairs): catch it.
		var falling := not stairs and not is_on_floor() and velocity.y < -0.5 				and local.y > float(info.lowest) and local.y < float(info.top) + 0.3
		# At the top, walking toward the drop: swing onto it to go down.
		var mounting := is_on_floor() and forward and facing.dot(out_world) > 0.5 				and local.y > float(info.top) - 0.3
		if walking_in or falling or mounting:
			_ladder_ship = ship
			_ladder_index = index
			velocity = Vector3.ZERO
			if mounting:
				var start := ship.ladder_point(info, float(info.top) + 0.2) + (info.out as Vector3) * _standoff(info)
				global_position = ship.global_transform * start
			return true
	return false


## On a ladder or stairs: W/S move up and down it, in the ship's frame so a
## moving ship carries you. Off the bottom onto the floor, over the top onto the
## deck above, or Space to let go. On stairs W goes the way you face (up or down).
func _climb(delta: float) -> void:
	var ship := _ladder_ship
	var info := ship.ladder_info(_ladder_index)
	var to_world := ship.global_transform
	var local := to_world.affine_inverse() * global_position
	var out: Vector3 = info.out
	var bottom: float = info.bottom
	var top: float = info.top

	if Input.is_action_just_pressed("jump"):
		_let_go_of_ladder()
		velocity = ship.global_basis * (out * 3.0) + Vector3.UP * 2.0
		move_and_slide()
		return

	var updown := Input.get_axis("move_backward", "move_forward")
	if info.kind == "stairs" and (-global_basis.z).dot(ship.global_basis * out) > 0.0:
		updown = -updown  # Facing down the stairs: W walks down.
	var speed := climb_speed * (1.6 if Input.is_action_pressed("sprint") else 1.0)
	local.y += updown * speed * delta
	# Ease onto the climbing line (ladders and stairs can lean).
	var line: Vector3 = ship.ladder_point(info, local.y) + out * _standoff(info)
	var blend := 1.0 - exp(-15.0 * delta)
	local.x = lerpf(local.x, line.x, blend)
	local.z = lerpf(local.z, line.z, blend)

	if updown < 0.0 and local.y <= bottom - 0.25:
		_let_go_of_ladder()  # Feet at the floor: back to walking.
		global_position = to_world * local
		return
	if updown > 0.0 and local.y >= top + 0.45:
		# Over the top onto the deck above, climbing over a railing if there is one.
		_let_go_of_ladder()
		var spot: Variant = _ladder_landing(ship, info)
		if spot != null:
			global_position = spot
			velocity = Vector3.ZERO
		else:
			global_position = to_world * local
			velocity = ship.global_basis * (-out * 2.5) + Vector3.UP * 1.0
			move_and_slide()
		return
	local.y = clampf(local.y, minf(float(info.lowest), local.y), top + 0.45)
	global_position = to_world * local
	velocity = Vector3.ZERO


## How far toward the open side the body sits: clear of a ladder's rungs, or
## right on the treads of stairs.
func _standoff(info: Dictionary) -> float:
	return 0.0 if info.kind == "stairs" else LADDER_STANDOFF


## Where to stand after climbing off the top of a ladder: the nearest spot
## past the top rung (away from the open side) with deck to stand on and room
## for the body, or null if there isn't one.
func _ladder_landing(ship: Ship, info: Dictionary) -> Variant:
	var top: float = info.top
	var out: Vector3 = info.out
	var to_world := ship.global_transform
	var space := get_world_3d().direct_space_state
	var shape_offset := ($CollisionShape3D as CollisionShape3D).position
	var body := PhysicsShapeQueryParameters3D.new()
	body.shape = ($CollisionShape3D as CollisionShape3D).shape
	body.exclude = [get_rid()]
	for distance in [0.45, 0.7, 0.95, 1.2, 1.5]:
		var above := to_world * (ship.ladder_point(info, top) - out * float(distance) + Vector3.UP * 1.6)
		var ray := PhysicsRayQueryParameters3D.create(above, above + Vector3.DOWN * 2.4)
		ray.exclude = [get_rid()]
		var hit := space.intersect_ray(ray)
		if hit.is_empty() or (hit.normal as Vector3).angle_to(Vector3.UP) > floor_max_angle:
			continue
		var feet: Vector3 = hit.position + Vector3.UP * 0.03
		var height := (to_world.affine_inverse() * feet).y
		if height < top - 0.3 or height > top + 1.2:
			continue
		body.transform = Transform3D(global_basis, feet + shape_offset)
		if space.intersect_shape(body, 1).is_empty():
			return feet
	return null


func _let_go_of_ladder() -> void:
	_ladder_ship = null
	_ladder_index = -1
	_ladder_cooldown = 0.4


## Doorways: if walking is blocked, look for a way through crouched, up to
## 0.24 m to either side and lifted over a sill, with the whole path clear (so
## this never goes through a wall). If found, ease through it, ducking if needed.
func _squeeze_through(delta: float) -> bool:
	var horizontal := Vector3(velocity.x, 0.0, velocity.z)
	if horizontal.length() < 0.5 or not test_move(global_transform, horizontal * delta):
		return false
	var direction := horizontal.normalized()
	var right := direction.cross(Vector3.UP).normalized()
	for lateral: float in [0.0, 0.08, -0.08, 0.16, -0.16, 0.24, -0.24]:
		for lift: float in [0.08, 0.3]:
			var clear := true
			for distance: float in [0.15, 0.3, 0.45]:
				if not _fits(direction * distance + right * lateral, crouch_height, lift):
					clear = false
					break
			if not clear:
				continue
			if not _fits(direction * 0.3 + right * lateral, _stand_height, lift):
				_duck_timer = 0.5
				_set_crouching(true)
			var step := minf(horizontal.length() * delta, 0.15)
			var sideways := clampf(lateral, -0.04, 0.04)  # Slide over a bit each frame.
			global_position += right * sideways + direction * step + Vector3.UP * maxf(lift - 0.08, 0.0)
			velocity.y = 0.0
			return true
	return false


## Crouch while Ctrl is held, while ducking through a low opening, and for as
## long as there's no headroom to stand.
func _update_crouch(delta: float, direction: Vector3) -> void:
	_duck_timer = maxf(_duck_timer - delta, 0.0)
	if not _crouching and is_on_floor() and direction.length() > 0.1:
		# Head would hit, but crouched we fit (also checked lifted over a door sill): duck.
		for lift in [0.08, 0.35]:
			var ahead := direction * 0.3
			if _fits(ahead, crouch_height, lift) and not _fits(ahead, _stand_height, lift):
				_duck_timer = 0.5
	var want := Input.is_action_pressed("crouch") or _duck_timer > 0.0
	if not want and _crouching and not _fits(Vector3.ZERO, _stand_height):
		want = true  # Something overhead: stay down.
	_set_crouching(want)


func _set_crouching(crouch: bool) -> void:
	if crouch == _crouching:
		return
	_crouching = crouch
	var height := crouch_height if crouch else _stand_height
	var collision := $CollisionShape3D as CollisionShape3D
	(collision.shape as CapsuleShape3D).height = height
	collision.position.y = height * 0.5
	var mesh := $MeshInstance3D as MeshInstance3D
	mesh.scale.y = height / _stand_height
	mesh.position.y = height * 0.5


## True if a body of this height fits with its feet at our position + offset,
## lifted this far (a little, so the floor itself doesn't count).
func _fits(offset: Vector3, height: float, lift := 0.08) -> bool:
	var capsule := CapsuleShape3D.new()
	capsule.radius = _capsule_radius()
	capsule.height = height
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = capsule
	query.transform = Transform3D(Basis(), global_position + offset + Vector3.UP * (height * 0.5 + lift))
	query.exclude = [get_rid()]
	return get_world_3d().direct_space_state.intersect_shape(query, 1).is_empty()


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
		var previous := _driving
		_driving = driving
		if _driving:
			if _helm_door < 0:
				_helm_door = 0
			_driving.activate_camera()
		else:
			camera.make_current()
			if previous != null:
				# Step back out of the helm door we came in by.
				global_position = previous.helm_door_exit(maxi(_helm_door, 0))
				velocity = Vector3.ZERO
			_helm_door = -1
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

	if _ladder_ship != null:
		prompt.text = "W/S  climb    Space  let go"
		return

	var button := _looked_at_in_group("launch_button", LAUNCH_BUTTON_RANGE)
	if button != null:
		var silo: MissileSilo = button.get_meta("silo")
		if silo.is_busy():
			prompt.text = "Missile silo reloading"
		else:
			prompt.text = "Press F to LAUNCH THE MISSILE"
			if Input.is_action_just_pressed("interact"):
				silo.request_launch.rpc_id(1)
		return

	for ship: Ship in get_tree().get_nodes_in_group("ship"):
		var door := ship.helm_door_near(global_position)
		if door < 0:
			continue
		if ship.driver_id != 0:
			prompt.text = "Someone else is at the helm"
		else:
			prompt.text = "Press F to take the helm"
			if Input.is_action_just_pressed("interact"):
				_helm_door = door
				ship.request_drive.rpc_id(1)
		return
	prompt.text = ""


## The aircraft under the crosshair within INTERACT_RANGE, or null.
func _aircraft_in_view() -> Node:
	return _looked_at_in_group("aircraft", maxf(INTERACT_RANGE, 10.0))


## Whatever is under the crosshair within `reach`, if it's in `group`; else null.
func _looked_at_in_group(group: String, reach: float) -> Node:
	var from := camera.global_position
	var query := PhysicsRayQueryParameters3D.create(from, from - camera.global_basis.z * reach)
	query.exclude = [get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	if hit and hit.collider.is_in_group(group):
		return hit.collider
	return null


## Every peer: hide this player (body and collision) while they're inside at
## a ship's helm or in an aircraft's cockpit.
func _update_presence() -> void:
	var id := name.to_int()
	var at_helm := false
	for ship: Ship in get_tree().get_nodes_in_group("ship"):
		if ship.driver_id == id:
			at_helm = true
	var away := at_helm or _piloting_aircraft != null
	if visible == away:
		visible = not away
		$CollisionShape3D.disabled = away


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
