extends CharacterBody3D
## Flyable WWII Mitsubishi A6M2 "Zero" fighter with multiplayer sync.
##
## Controls (when piloting):
##   W / S            Throttle up / down
##   Shift            WEP boost (125% power)
##   Mouse or A / D   Roll & Pitch (with natural bank-to-turn yaw)
##   Q / E            Rudder yaw
##   LMB / Space      Fire twin wing tracers
##   C                Toggle 3rd-person chase / 1st-person cockpit camera
##   G                Toggle landing gear (auto-retracts above 14m)
##   R                Reset plane onto launch deck
##   F                Enter / Exit cockpit

@export var max_cruise_speed := 62.0
@export var boost_speed := 88.0
@export var takeoff_speed := 22.0
@export var thrust_accel := 28.0
@export var drag := 0.35
@export var pitch_rate := 1.85
@export var roll_rate := 2.65
@export var yaw_rate := 0.95
@export var bank_turn_factor := 0.85
@export var mouse_sensitivity := 0.0045
@export var interact_distance := 8.5

## Replicated state (synced via MultiplayerSynchronizer)
var pilot_id: int = 0
var throttle: float = 0.0
var gear_deployed: float = 1.0
var air_speed: float = 0.0

var _home_transform: Transform3D
var _cockpit_view := false
var _manual_gear := false
var _gear_target := 1.0
var _pitch_input := 0.0
var _roll_input := 0.0
var _fire_cooldown := 0.0
var _prop_angle := 0.0
var _chase_pos := Vector3.ZERO
var _muzzle_timer := 0.0
var _local_nearby := false
## Ship the parked plane is resting on (nobody flying it), and where on its deck.
## The host keeps the plane there so it travels with the ship.
var _carrier: Node3D = null
var _deck_offset := Transform3D.IDENTITY

@onready var model_root: Node3D = $Model
@onready var chase_camera: Camera3D = $ChaseCamera
@onready var cockpit_camera: Camera3D = $CockpitCamera
@onready var muzzle_light: OmniLight3D = $MuzzleLight
@onready var hud_layer: CanvasLayer = $FlightHUD
@onready var prompt_label: Label = $FlightHUD/PromptLabel
@onready var telemetry_panel: PanelContainer = $FlightHUD/TelemetryPanel
@onready var telemetry_label: Label = $FlightHUD/TelemetryPanel/Margin/TelemetryLabel
@onready var controls_label: Label = $FlightHUD/ControlsLabel

var _prop_pivot: Node3D
var _prop_solid: Node3D
var _prop_blur: Node3D
var _prop_disc: Node3D
var _left_gear: Node3D
var _right_gear: Node3D
var _pilot_mesh: Node3D

var _tracer_mesh: BoxMesh
var _tracer_mat: StandardMaterial3D


func _ready() -> void:
	add_to_group("aircraft")
	_home_transform = global_transform
	_chase_pos = global_transform * Vector3(0.0, 3.2, 11.5)
	chase_camera.top_level = true

	_prop_pivot = model_root.find_child("PropellerPivot", true, false) as Node3D
	_prop_solid = model_root.find_child("propeller", true, false) as Node3D
	_prop_blur = model_root.find_child("propblur", true, false) as Node3D
	_prop_disc = model_root.find_child("propdisc", true, false) as Node3D
	_left_gear = model_root.find_child("LeftGearPivot", true, false) as Node3D
	_right_gear = model_root.find_child("RightGearPivot", true, false) as Node3D
	_pilot_mesh = model_root.find_child("PilotGroup", true, false) as Node3D

	_tracer_mesh = BoxMesh.new()
	_tracer_mesh.size = Vector3(0.09, 0.09, 2.6)
	_tracer_mat = StandardMaterial3D.new()
	_tracer_mat.albedo_color = Color(1.0, 0.85, 0.35)
	_tracer_mat.emission_enabled = true
	_tracer_mat.emission = Color(1.0, 0.65, 0.15)
	_tracer_mat.emission_energy_multiplier = 6.0
	_tracer_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	if multiplayer:
		multiplayer.peer_disconnected.connect(_on_peer_disconnected)

	_apply_gear_pose()
	_update_prop_visuals(0.0)
	_update_hud_visibility()


func _is_local_pilot() -> bool:
	return pilot_id != 0 and multiplayer != null and pilot_id == multiplayer.get_unique_id()


func _unhandled_input(event: InputEvent) -> void:
	if not _is_local_pilot():
		return

	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F:
		var exit_pos := global_transform * Vector3(-2.6, 0.8, 0.4)
		request_exit.rpc_id(1, multiplayer.get_unique_id(), exit_pos)
		get_viewport().set_input_as_handled()
		return

	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		_roll_input = clampf(_roll_input - event.relative.x * mouse_sensitivity, -1.0, 1.0)
		_pitch_input = clampf(_pitch_input - event.relative.y * mouse_sensitivity, -1.0, 1.0)
	elif event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_C:
				_cockpit_view = not _cockpit_view
				_activate_pilot_camera()
			KEY_G:
				_manual_gear = true
				_gear_target = 0.0 if _gear_target > 0.5 else 1.0
			KEY_R:
				_reset_to_deck()
	elif event.is_action_pressed("ui_cancel"):
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	elif event is InputEventMouseButton and event.pressed:
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _physics_process(delta: float) -> void:
	_update_prop_visuals(delta)
	_apply_gear_pose()

	if _muzzle_timer > 0.0:
		_muzzle_timer -= delta
		muzzle_light.visible = _muzzle_timer > 0.0
	else:
		muzzle_light.visible = false

	if _is_local_pilot():
		_fly_step(delta)
		_keep_pilot_player_seated()
		_update_camera(delta)
		_update_telemetry()
	else:
		_check_local_player_proximity()
		if pilot_id == 0 and is_multiplayer_authority():
			throttle = move_toward(throttle, 0.0, delta * 0.6)
			air_speed = move_toward(air_speed, 0.0, delta * 15.0)
			gear_deployed = move_toward(gear_deployed, 1.0, delta * 0.8)
			if _carrier != null and is_instance_valid(_carrier):
				# Parked on a ship: ride along with it.
				global_transform = _carrier.global_transform * _deck_offset
				velocity = Vector3.ZERO
			else:
				_carrier = null
				if not is_on_floor():
					velocity.y -= 9.8 * delta
					velocity.x = move_toward(velocity.x, 0.0, delta * 5.0)
					velocity.z = move_toward(velocity.z, 0.0, delta * 5.0)
				else:
					velocity = Vector3(0.0, -0.1, 0.0)  # Keep touching the floor so it's detected.
				move_and_slide()
				_park_if_on_ship()


## Host, nobody flying: if the plane is resting on a ship's deck, attach it there.
func _park_if_on_ship() -> void:
	if not is_on_floor():
		return
	for i in get_slide_collision_count():
		var collider := get_slide_collision(i).get_collider()
		if collider != null and collider.has_meta("ship"):
			_carrier = collider.get_meta("ship") as Node3D
			_deck_offset = _carrier.global_transform.affine_inverse() * global_transform
			return


func _fly_step(delta: float) -> void:
	# Throttle control: W increases, S decreases; holds setting automatically.
	var thr_dir := Input.get_action_strength("move_forward") - Input.get_action_strength("move_backward")
	throttle = clampf(throttle + thr_dir * 0.75 * delta, 0.0, 1.0)
	var boosting := Input.is_action_pressed("sprint") and throttle > 0.1
	var effective_throttle := throttle * (1.25 if boosting else 1.0)

	# Keyboard pitch/roll/yaw layered smoothly with mouse deflection.
	var key_roll := Input.get_action_strength("move_left") - Input.get_action_strength("move_right")
	var key_pitch := 0.0
	if Input.is_key_pressed(KEY_UP):
		key_pitch -= 1.0
	if Input.is_key_pressed(KEY_DOWN):
		key_pitch += 1.0
	var yaw_input := 0.0
	if Input.is_key_pressed(KEY_Q):
		yaw_input += 1.0
	if Input.is_key_pressed(KEY_E):
		yaw_input -= 1.0

	# Decay mouse stick deflection back toward center so flying feels effortless.
	_pitch_input = lerpf(_pitch_input, 0.0, clampf(delta * 4.5, 0.0, 1.0))
	_roll_input = lerpf(_roll_input, 0.0, clampf(delta * 4.5, 0.0, 1.0))

	var pitch_cmd := clampf(_pitch_input + key_pitch, -1.0, 1.0)
	var roll_cmd := clampf(_roll_input + key_roll, -1.0, 1.0)

	var forward := -global_basis.z
	var up := global_basis.y
	var on_ground := is_on_floor()

	# Speed responsiveness: more control authority once airflow picks up.
	var control_scale := clampf(air_speed / 18.0, 0.25, 1.0)

	if on_ground and air_speed < takeoff_speed * 0.75:
		# Ground taxiing / takeoff roll: steer on deck with Q/E or A/D, allow pulling nose up near takeoff.
		rotate_y((yaw_input + roll_cmd * 0.6) * 0.9 * delta)
		if pitch_cmd > 0.1 and air_speed > takeoff_speed * 0.55:
			rotate_object_local(Vector3.RIGHT, pitch_cmd * 0.7 * delta)
	else:
		# Full 6-DOF WWII dogfighter rotation.
		rotate_object_local(Vector3.RIGHT, pitch_cmd * pitch_rate * control_scale * delta)
		rotate_object_local(Vector3.BACK, -roll_cmd * roll_rate * control_scale * delta)
		rotate_object_local(Vector3.UP, yaw_input * yaw_rate * control_scale * delta)

		# Bank-to-turn yaw coupling: banking naturally curves your flight path.
		var bank_amount := clampf(-global_basis.x.y, -1.0, 1.0)
		rotate_y(bank_amount * bank_turn_factor * control_scale * delta)

		# Gentle auto-level roll damping when not giving roll input near level flight.
		if absf(roll_cmd) < 0.05 and absf(bank_amount) < 0.25 and up.y > 0.5:
			rotate_object_local(Vector3.BACK, -bank_amount * 0.6 * delta)

	# Keep basis orthonormal after incremental rotations.
	global_basis = global_basis.orthonormalized()
	forward = -global_basis.z

	# Airspeed & energy model (gravity accelerates dives, slows steep climbs).
	var target_speed := (boost_speed if boosting else max_cruise_speed) * throttle
	var launch_bonus := 1.65 if (on_ground and throttle > 0.45) else 1.0
	if effective_throttle > 0.01:
		air_speed = move_toward(air_speed, target_speed, thrust_accel * launch_bonus * delta)
	else:
		air_speed = move_toward(air_speed, 0.0, (drag * 25.0 + (12.0 if on_ground else 4.0)) * delta)

	# Pitch energy exchange while airborne.
	if not on_ground:
		var climb_factor := forward.y  # +1 straight up, -1 straight down
		air_speed = clampf(air_speed - climb_factor * 14.0 * delta, 0.0, boost_speed * 1.15)

	# Compute flight velocity with lift vs gravity.
	var desired_vel := forward * air_speed
	var lift_ratio := clampf(air_speed / takeoff_speed, 0.0, 1.0)
	if not on_ground:
		var sink := (1.0 - lift_ratio) * 14.0
		desired_vel.y -= sink
	elif air_speed >= takeoff_speed and pitch_cmd > 0.05:
		desired_vel.y = maxf(desired_vel.y, 6.0)
	else:
		# Keep tires planted on deck until takeoff speed / pull-up.
		desired_vel.y = minf(desired_vel.y, -1.5)

	velocity = velocity.lerp(desired_vel, clampf(delta * 6.0, 0.0, 1.0))
	move_and_slide()

	# Prevent plunging endlessly under the ocean: skim bounce off the water.
	var water_y := _water_surface_y()
	if not is_nan(water_y) and global_position.y < water_y + 1.1:
		global_position.y = water_y + 1.1
		velocity.y = maxf(velocity.y, 4.0)
		air_speed = maxf(air_speed * 0.85, 16.0)
		# Level nose slightly upward on water skim.
		if forward.y < 0.0:
			rotate_object_local(Vector3.RIGHT, 1.8 * delta)

	# Auto-retract landing gear cleanly once climbing out.
	if not _manual_gear:
		var alt := global_position.y - (water_y if not is_nan(water_y) else 0.0)
		_gear_target = 0.0 if (not on_ground and alt > 14.0 and air_speed > takeoff_speed) else 1.0
	gear_deployed = move_toward(gear_deployed, _gear_target, delta * 1.2)

	# Twin wing guns: Left Mouse Button or Space.
	_fire_cooldown = maxf(_fire_cooldown - delta, 0.0)
	var firing := (Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED) or Input.is_action_pressed("jump")
	if firing and _fire_cooldown <= 0.0:
		_fire_cooldown = 0.09
		_fire_guns.rpc(global_position, global_basis, velocity)


func _update_camera(delta: float) -> void:
	if _cockpit_view:
		return
	var desired_pos := global_transform * Vector3(0.0, 3.1, 11.2)
	_chase_pos = _chase_pos.lerp(desired_pos, clampf(delta * 8.0, 0.0, 1.0))
	chase_camera.global_position = _chase_pos
	var look_target := global_transform * Vector3(0.0, 0.6, -18.0)
	var cam_up := global_basis.y.lerp(Vector3.UP, 0.55).normalized()
	chase_camera.look_at(look_target, cam_up)
	var target_fov := lerpf(74.0, 92.0, clampf(air_speed / boost_speed, 0.0, 1.0))
	chase_camera.fov = lerpf(chase_camera.fov, target_fov, clampf(delta * 5.0, 0.0, 1.0))


func _update_prop_visuals(delta: float) -> void:
	if _prop_pivot == null:
		return
	var rpm_norm := throttle if pilot_id != 0 else 0.0
	var idle_spin := 10.0 if pilot_id != 0 else 0.0
	var spin_speed := idle_spin + rpm_norm * 55.0
	_prop_angle += spin_speed * delta
	_prop_pivot.rotation.z = _prop_angle

	if _prop_solid:
		_prop_solid.visible = rpm_norm < 0.35
	if _prop_blur:
		_prop_blur.visible = rpm_norm >= 0.35 and rpm_norm < 0.7
	if _prop_disc:
		_prop_disc.visible = rpm_norm >= 0.7


func _apply_gear_pose() -> void:
	var angle := deg_to_rad(85.0 * gear_deployed)
	if _left_gear:
		_left_gear.rotation.z = -angle
	if _right_gear:
		_right_gear.rotation.z = angle


func _reset_to_deck() -> void:
	var ship := get_tree().get_first_node_in_group("ship") as Node3D
	if ship != null:
		global_transform = ship.global_transform * Transform3D(Basis.IDENTITY, Vector3(0.0, 7.8, -111.0))
	else:
		global_transform = _home_transform
	velocity = Vector3.ZERO
	air_speed = 0.0
	throttle = 0.0
	_manual_gear = false
	_gear_target = 1.0
	gear_deployed = 1.0
	_chase_pos = global_transform * Vector3(0.0, 3.2, 11.5)


func _keep_pilot_player_seated() -> void:
	var p := _get_player_node(pilot_id)
	if p:
		p.global_position = global_transform * Vector3(0.0, 0.1, 0.35)


func _check_local_player_proximity() -> void:
	_local_nearby = false
	if multiplayer == null or pilot_id != 0:
		_update_hud_visibility()
		return
	var my_id := multiplayer.get_unique_id()
	var p := _get_player_node(my_id)
	if p and p.global_position.distance_to(global_position) <= interact_distance:
		_local_nearby = true
	_update_hud_visibility()


func _update_hud_visibility() -> void:
	var piloting := _is_local_pilot()
	telemetry_panel.visible = piloting
	controls_label.visible = piloting
	prompt_label.visible = false
	if _pilot_mesh:
		_pilot_mesh.visible = (not piloting) or (not _cockpit_view)


func _update_telemetry() -> void:
	var water_y := _water_surface_y()
	var alt := global_position.y - (water_y if not is_nan(water_y) else 0.0)
	var kts := air_speed * 1.94384
	var thr_pct := int(round(throttle * (125.0 if Input.is_action_pressed("sprint") and throttle > 0.1 else 100.0)))
	var gear_str := "DOWN" if gear_deployed > 0.5 else "UP"
	telemetry_label.text = "A6M2 ZERO\nTHR: %d%%   SPD: %d kt   ALT: %d m   GEAR: %s" % [thr_pct, int(round(kts)), int(round(alt)), gear_str]


func _activate_pilot_camera() -> void:
	if not _is_local_pilot():
		return
	if _cockpit_view:
		cockpit_camera.make_current()
	else:
		chase_camera.make_current()
	_update_hud_visibility()


func _get_player_node(peer_id: int) -> CharacterBody3D:
	for node in get_tree().get_nodes_in_group("player"):
		if node is CharacterBody3D and node.name == str(peer_id):
			return node as CharacterBody3D
	return null


func _water_surface_y() -> float:
	for water in get_tree().get_nodes_in_group("water"):
		if water.has_method("surface_height"):
			return water.surface_height()
	return NAN


@rpc("any_peer", "call_local", "reliable")
func request_enter(peer_id: int) -> void:
	if not multiplayer.is_server():
		return
	if pilot_id != 0:
		return
	_assign_pilot.rpc(peer_id)


@rpc("any_peer", "call_local", "reliable")
func _assign_pilot(peer_id: int) -> void:
	var sender := multiplayer.get_remote_sender_id()
	if sender != 0 and sender != 1:
		return
	pilot_id = peer_id
	_carrier = null  # The pilot flies it now; it re-parks if left on a deck.
	set_multiplayer_authority(peer_id)
	var p := _get_player_node(peer_id)
	if p and p.has_method("set_piloting_aircraft"):
		p.set_piloting_aircraft(self, true)
	if _is_local_pilot():
		_cockpit_view = false
		_chase_pos = global_transform * Vector3(0.0, 3.2, 11.5)
		chase_camera.global_position = _chase_pos
		_activate_pilot_camera()
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	_update_hud_visibility()


@rpc("any_peer", "call_local", "reliable")
func request_exit(peer_id: int, exit_pos: Vector3) -> void:
	if not multiplayer.is_server():
		return
	if pilot_id != peer_id:
		return
	_release_pilot.rpc(peer_id, exit_pos)


@rpc("any_peer", "call_local", "reliable")
func _release_pilot(peer_id: int, exit_pos: Vector3) -> void:
	var sender := multiplayer.get_remote_sender_id()
	if sender != 0 and sender != 1:
		return
	var was_local := _is_local_pilot()
	pilot_id = 0
	set_multiplayer_authority(1)
	var p := _get_player_node(peer_id)
	if p:
		p.global_position = exit_pos
		if p.has_method("set_piloting_aircraft"):
			p.set_piloting_aircraft(null, false)
	if was_local:
		_cockpit_view = false
	_update_hud_visibility()


func _on_peer_disconnected(peer_id: int) -> void:
	if multiplayer.is_server() and pilot_id == peer_id:
		_release_pilot.rpc(peer_id, global_transform * Vector3(-2.6, 0.8, 0.4))


@rpc("any_peer", "call_local", "unreliable")
func _fire_guns(origin: Vector3, basis_dir: Basis, plane_vel: Vector3) -> void:
	_muzzle_timer = 0.05
	var forward := -basis_dir.z
	var offsets := [Vector3(-2.05, -0.05, -1.2), Vector3(2.05, -0.05, -1.2)]
	var parent_node := get_parent()
	if parent_node == null:
		return
	for off: Vector3 in offsets:
		var bolt := MeshInstance3D.new()
		bolt.mesh = _tracer_mesh
		bolt.material_override = _tracer_mat
		bolt.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		parent_node.add_child(bolt)
		bolt.global_position = origin + basis_dir * off
		bolt.global_basis = basis_dir
		var speed_vec := plane_vel + forward * 240.0
		var tween := bolt.create_tween()
		tween.tween_property(bolt, "global_position", bolt.global_position + speed_vec * 1.4, 1.4)
		tween.tween_callback(bolt.queue_free)
