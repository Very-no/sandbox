extends CharacterBody3D
## Arcade-style flyable WWII Mitsubishi A6M2 "Zero" fighter with multiplayer sync
## and a server-authoritative health system ready for ship/plane combat.
##
## Combat API:
##   plane.take_damage(amount, attacker_peer_id)  # Safe to call from any peer
##   plane.heal(amount)
##
## Controls (when piloting):
##   Mouse / A D      Steer (point where you want to fly; auto-banks & levels)
##   W / S            Speed up / Brake (auto-cruises once airborne)
##   Shift            Boost
##   LMB / Space      Fire twin wing tracers
##   C                Toggle 3rd-person chase / 1st-person cockpit camera
##   G                Toggle landing gear (auto-retracts when climbing)
##   R                Reset plane onto Battleship deck
##   F                Exit cockpit

signal health_changed(current: float, max_hp: float)
signal destroyed(attacker_peer_id: int)

const HP_COLOR_HIGH := Color(0.35, 1.0, 0.45)
const HP_COLOR_MID := Color(1.0, 0.75, 0.2)
const HP_COLOR_LOW := Color(1.0, 0.3, 0.25)

@export_group("Flight")
@export var min_cruise_speed := 32.0
@export var max_cruise_speed := 65.0
@export var boost_speed := 95.0
@export var accel_rate := 38.0
@export var brake_rate := 42.0
@export var turn_speed := 1.8
@export var pitch_speed := 1.5
@export var max_pitch_deg := 65.0
@export var max_bank_deg := 52.0
@export var mouse_sensitivity := 0.0028

@export_group("Combat & Health")
@export var max_health := 100.0
@export var gun_damage := 12.0
@export var gun_range := 420.0
@export var respawn_delay := 4.0
## Slowly repair while parked undamaged on a ship deck (HP per second).
@export var deck_repair_rate := 8.0

## Replicated state (synced via MultiplayerSynchronizer)
var pilot_id: int = 0
var throttle: float = 0.0
var gear_deployed: float = 1.0
var air_speed: float = 0.0
var health: float = 100.0
var is_destroyed: bool = false

var _home_transform: Transform3D
var _cockpit_view := false
var _manual_gear := false
var _gear_target := 1.0
var _airborne := false
var _start_airborne := false

## Smooth arcade aim angles (target vs smoothed current)
var _target_yaw := 0.0
var _target_pitch := 0.0
var _yaw := 0.0
var _pitch := 0.0
var _bank := 0.0

var _fire_cooldown := 0.0
var _prop_angle := 0.0
var _chase_pos := Vector3.ZERO
var _muzzle_timer := 0.0
var _damage_flash := 0.0
var _smoke_timer := 0.0
var _respawn_timer := 0.0
var _last_displayed_hp := -1.0

## Ship the parked plane is resting on (nobody flying it), and where on its deck.
## The host keeps the plane there so it travels with the ship.
var _carrier: Node3D = null
var _deck_offset := Transform3D.IDENTITY

@onready var model_root: Node3D = $Model
@onready var fuselage_col: CollisionShape3D = $FuselageCollision
@onready var wings_col: CollisionShape3D = $WingsCollision
@onready var gear_col: CollisionShape3D = $GearCollision
@onready var chase_camera: Camera3D = $ChaseCamera
@onready var cockpit_camera: Camera3D = $CockpitCamera
@onready var muzzle_light: OmniLight3D = $MuzzleLight
@onready var health_sync: MultiplayerSynchronizer = $HealthSynchronizer
@onready var hud_layer: CanvasLayer = $FlightHUD
@onready var damage_flash_rect: ColorRect = $FlightHUD/DamageFlash
@onready var prompt_label: Label = $FlightHUD/PromptLabel
@onready var telemetry_panel: PanelContainer = $FlightHUD/TelemetryPanel
@onready var telemetry_label: Label = $FlightHUD/TelemetryPanel/Margin/VBox/TelemetryLabel
@onready var health_bar: ProgressBar = %HealthBar
@onready var health_label: Label = %HealthLabel
@onready var controls_label: Label = $FlightHUD/ControlsLabel
@onready var aim_reticle: Control = $FlightHUD/AimReticle

var _prop_pivot: Node3D
var _prop_solid: Node3D
var _prop_blur: Node3D
var _prop_disc: Node3D
var _left_gear: Node3D
var _right_gear: Node3D
var _pilot_mesh: Node3D

var _tracer_mesh: BoxMesh
var _tracer_mat: StandardMaterial3D
var _smoke_mesh: SphereMesh
var _hp_fill_style: StyleBoxFlat

## World-space billboard health bar shown above the plane to non-pilots.
var _world_hp_root: Node3D
var _world_hp_fill: MeshInstance3D
var _world_hp_fill_mat: StandardMaterial3D
const WORLD_HP_WIDTH := 4.4


func _ready() -> void:
	add_to_group("aircraft")
	health = max_health
	_home_transform = global_transform
	_sync_angles_from_basis()
	_chase_pos = global_transform * Vector3(0.0, 3.4, 11.5)
	chase_camera.top_level = true

	_prop_pivot = model_root.find_child("PropellerPivot", true, false) as Node3D
	_prop_solid = model_root.find_child("propeller", true, false) as Node3D
	_prop_blur = model_root.find_child("propblur", true, false) as Node3D
	_prop_disc = model_root.find_child("propdisc", true, false) as Node3D
	_left_gear = model_root.find_child("LeftGearPivot", true, false) as Node3D
	_right_gear = model_root.find_child("RightGearPivot", true, false) as Node3D
	_pilot_mesh = model_root.find_child("PilotGroup", true, false) as Node3D

	_tracer_mesh = BoxMesh.new()
	_tracer_mesh.size = Vector3(0.1, 0.1, 2.8)
	_tracer_mat = StandardMaterial3D.new()
	_tracer_mat.albedo_color = Color(1.0, 0.85, 0.35)
	_tracer_mat.emission_enabled = true
	_tracer_mat.emission = Color(1.0, 0.65, 0.15)
	_tracer_mat.emission_energy_multiplier = 6.0
	_tracer_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	_smoke_mesh = SphereMesh.new()
	_smoke_mesh.radius = 0.45
	_smoke_mesh.height = 0.9
	_smoke_mesh.radial_segments = 8
	_smoke_mesh.rings = 4

	# Duplicate fill style so each plane instance tints its own bar independently.
	var base_fill := health_bar.get_theme_stylebox("fill")
	if base_fill is StyleBoxFlat:
		_hp_fill_style = base_fill.duplicate() as StyleBoxFlat
		health_bar.add_theme_stylebox_override("fill", _hp_fill_style)
	health_bar.max_value = max_health
	health_bar.value = health

	_build_world_health_bar()

	if multiplayer:
		multiplayer.peer_disconnected.connect(_on_peer_disconnected)

	if _start_airborne:
		_airborne = true
		air_speed = min_cruise_speed + 8.0
		throttle = clampf(air_speed / max_cruise_speed, 0.0, 1.0)
		gear_deployed = 0.0
		_gear_target = 0.0

	_apply_gear_pose()
	_update_prop_visuals(0.0)
	_update_health_ui()
	_update_hud_visibility()


## Called before adding to tree (e.g. P-key mid-air spawn) so the plane launches already flying.
func start_airborne() -> void:
	_start_airborne = true


func _build_world_health_bar() -> void:
	_world_hp_root = Node3D.new()
	_world_hp_root.name = "WorldHealthBar"
	_world_hp_root.position = Vector3(0.0, 3.2, 0.0)
	add_child(_world_hp_root)

	var bg_mesh := QuadMesh.new()
	bg_mesh.size = Vector2(WORLD_HP_WIDTH + 0.18, 0.42)
	var bg_mat := StandardMaterial3D.new()
	bg_mat.albedo_color = Color(0.04, 0.07, 0.1, 0.78)
	bg_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	bg_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	bg_mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	bg_mat.no_depth_test = true
	bg_mat.render_priority = 10
	var bg := MeshInstance3D.new()
	bg.mesh = bg_mesh
	bg.material_override = bg_mat
	bg.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_world_hp_root.add_child(bg)

	var fill_mesh := QuadMesh.new()
	fill_mesh.size = Vector2(WORLD_HP_WIDTH, 0.28)
	_world_hp_fill_mat = StandardMaterial3D.new()
	_world_hp_fill_mat.albedo_color = HP_COLOR_HIGH
	_world_hp_fill_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_world_hp_fill_mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	_world_hp_fill_mat.no_depth_test = true
	_world_hp_fill_mat.render_priority = 11
	_world_hp_fill = MeshInstance3D.new()
	_world_hp_fill.mesh = fill_mesh
	_world_hp_fill.material_override = _world_hp_fill_mat
	_world_hp_fill.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_world_hp_root.add_child(_world_hp_fill)


func _is_local_pilot() -> bool:
	return pilot_id != 0 and multiplayer != null and pilot_id == multiplayer.get_unique_id()


func _sync_angles_from_basis() -> void:
	var e := global_basis.get_euler(EULER_ORDER_YXZ)
	_yaw = e.y
	_target_yaw = e.y
	_pitch = clampf(e.x, deg_to_rad(-max_pitch_deg), deg_to_rad(max_pitch_deg))
	_target_pitch = _pitch
	_bank = 0.0


## Public combat entry point — safe to call from any peer (host applies it).
func take_damage(amount: float, attacker_peer_id: int = 0) -> void:
	if amount <= 0.0 or is_destroyed:
		return
	if multiplayer != null and not multiplayer.is_server():
		request_damage.rpc_id(1, amount, attacker_peer_id)
		return
	_apply_damage_server(amount, attacker_peer_id)


## Public heal/repair entry point (host authoritative).
func heal(amount: float) -> void:
	if amount <= 0.0 or is_destroyed:
		return
	if multiplayer != null and not multiplayer.is_server():
		return
	health = clampf(health + amount, 0.0, max_health)


@rpc("any_peer", "call_local", "reliable")
func request_damage(amount: float, attacker_peer_id: int = 0) -> void:
	if multiplayer != null and not multiplayer.is_server():
		return
	_apply_damage_server(amount, attacker_peer_id)


func _apply_damage_server(amount: float, attacker_peer_id: int) -> void:
	if is_destroyed or amount <= 0.0:
		return
	health = clampf(health - amount, 0.0, max_health)
	_on_damaged_fx.rpc(health, max_health)
	if health <= 0.0:
		_destroy_server(attacker_peer_id)


func _destroy_server(attacker_peer_id: int) -> void:
	if is_destroyed:
		return
	is_destroyed = true
	_respawn_timer = respawn_delay
	var boom_pos := global_position
	if pilot_id != 0:
		var eject_pos := global_transform * Vector3(0.0, 2.5, 0.4)
		_release_pilot.rpc(pilot_id, eject_pos)
	_on_destroyed_fx.rpc(boom_pos, attacker_peer_id)


func _respawn_server() -> void:
	is_destroyed = false
	health = max_health
	set_multiplayer_authority(1)
	_reset_to_deck()
	_on_respawned_fx.rpc()


@rpc("any_peer", "call_local", "reliable")
func _on_damaged_fx(new_health: float, new_max: float) -> void:
	var sender := multiplayer.get_remote_sender_id() if multiplayer != null else 0
	if sender != 0 and sender != 1:
		return
	health = new_health
	health_changed.emit(new_health, new_max)
	if _is_local_pilot():
		_damage_flash = 0.42
	_update_health_ui()


@rpc("any_peer", "call_local", "reliable")
func _on_destroyed_fx(boom_pos: Vector3, attacker_peer_id: int) -> void:
	var sender := multiplayer.get_remote_sender_id() if multiplayer != null else 0
	if sender != 0 and sender != 1:
		return
	is_destroyed = true
	health = 0.0
	_set_plane_active(false)
	_spawn_explosion(boom_pos)
	destroyed.emit(attacker_peer_id)
	_update_health_ui()
	_update_hud_visibility()


@rpc("any_peer", "call_local", "reliable")
func _on_respawned_fx() -> void:
	var sender := multiplayer.get_remote_sender_id() if multiplayer != null else 0
	if sender != 0 and sender != 1:
		return
	is_destroyed = false
	health = max_health
	_set_plane_active(true)
	health_changed.emit(health, max_health)
	_update_health_ui()
	_update_hud_visibility()


func _set_plane_active(active: bool) -> void:
	model_root.visible = active
	fuselage_col.disabled = not active
	wings_col.disabled = not active
	gear_col.disabled = not active


func _unhandled_input(event: InputEvent) -> void:
	if not _is_local_pilot() or is_destroyed:
		return

	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F:
		var exit_pos := global_transform * Vector3(-2.6, 0.8, 0.4)
		request_exit.rpc_id(1, multiplayer.get_unique_id(), exit_pos)
		get_viewport().set_input_as_handled()
		return

	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		# Direct FPS-like arcade steering: move mouse where you want to fly.
		_target_yaw -= event.relative.x * mouse_sensitivity
		var max_p := deg_to_rad(max_pitch_deg)
		_target_pitch = clampf(_target_pitch - event.relative.y * mouse_sensitivity, -max_p, max_p)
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
	_sync_destroyed_state()
	_update_damage_flash(delta)
	_update_health_ui()

	if is_destroyed:
		if multiplayer != null and multiplayer.is_server():
			_respawn_timer -= delta
			if _respawn_timer <= 0.0:
				_respawn_server()
		return

	_update_prop_visuals(delta)
	_apply_gear_pose()
	_update_damage_smoke(delta)

	if _muzzle_timer > 0.0:
		_muzzle_timer -= delta
		muzzle_light.visible = _muzzle_timer > 0.0
	else:
		muzzle_light.visible = false

	if _is_local_pilot():
		_fly_arcade(delta)
		_keep_pilot_player_seated()
		_update_camera(delta)
		_update_telemetry()
	else:
		if pilot_id == 0 and is_multiplayer_authority():
			throttle = move_toward(throttle, 0.0, delta * 0.8)
			air_speed = move_toward(air_speed, 0.0, delta * 18.0)
			gear_deployed = move_toward(gear_deployed, 1.0, delta * 0.8)
			_airborne = false
			if _carrier != null and is_instance_valid(_carrier):
				# Parked on a ship: ride along with it and gently repair.
				global_transform = _carrier.global_transform * _deck_offset
				velocity = Vector3.ZERO
				if health < max_health and multiplayer.is_server():
					health = minf(max_health, health + deck_repair_rate * delta)
			else:
				_carrier = null
				if not is_on_floor():
					velocity.y -= 9.8 * delta
					velocity.x = move_toward(velocity.x, 0.0, delta * 5.0)
					velocity.z = move_toward(velocity.z, 0.0, delta * 5.0)
				else:
					velocity = Vector3(0.0, -0.1, 0.0)
				move_and_slide()
				_park_if_on_ship()


func _sync_destroyed_state() -> void:
	var should_be_active := not is_destroyed
	if model_root.visible != should_be_active:
		_set_plane_active(should_be_active)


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


func _fly_arcade(delta: float) -> void:
	var on_ground := is_on_floor()

	# Keyboard turning (A/D) & optional Up/Down pitch add directly to aim target.
	var key_turn := Input.get_action_strength("move_left") - Input.get_action_strength("move_right")
	_target_yaw += key_turn * turn_speed * delta
	var key_pitch := 0.0
	if Input.is_key_pressed(KEY_UP):
		key_pitch += 1.0
	if Input.is_key_pressed(KEY_DOWN):
		key_pitch -= 1.0
	var max_p := deg_to_rad(max_pitch_deg)
	_target_pitch = clampf(_target_pitch + key_pitch * pitch_speed * delta, -max_p, max_p)

	# Keep nose level while stationary on deck until moving.
	if on_ground and air_speed < 10.0:
		_target_pitch = clampf(_target_pitch, 0.0, deg_to_rad(18.0))

	# Speed control: W accelerates, S brakes, Shift boosts.
	# Once airborne, automatically holds a comfortable cruise speed so you never stall!
	var accel_in := Input.get_action_strength("move_forward")
	var brake_in := Input.get_action_strength("move_backward")
	var boosting := Input.is_action_pressed("sprint")

	if boosting:
		air_speed = move_toward(air_speed, boost_speed, accel_rate * 1.45 * delta)
	elif accel_in > 0.05:
		air_speed = move_toward(air_speed, max_cruise_speed, accel_rate * delta)
	elif brake_in > 0.05:
		var min_brake := 0.0 if on_ground else 14.0
		air_speed = move_toward(air_speed, min_brake, brake_rate * delta)
	elif _airborne:
		# Smoothly settle toward relaxed cruise speed when coasting.
		if air_speed < min_cruise_speed:
			air_speed = move_toward(air_speed, min_cruise_speed, accel_rate * 0.5 * delta)
		elif air_speed > max_cruise_speed:
			air_speed = move_toward(air_speed, max_cruise_speed, brake_rate * 0.45 * delta)
	else:
		# Rolling on deck with no input -> gently slow to a stop.
		air_speed = move_toward(air_speed, 0.0, 14.0 * delta)

	throttle = clampf(air_speed / max_cruise_speed, 0.0, 1.0)

	# Smoothly steer plane toward target yaw & pitch, auto-banking into turns!
	var prev_yaw := _yaw
	var steer_smooth := 1.0 - exp(-7.5 * delta)
	_yaw = lerp_angle(_yaw, _target_yaw, steer_smooth)
	_pitch = lerpf(_pitch, _target_pitch, steer_smooth)

	var yaw_rate_actual := angle_difference(prev_yaw, _yaw) / maxf(delta, 0.001)
	var desired_bank := 0.0
	if not on_ground or air_speed > 18.0:
		desired_bank = clampf(yaw_rate_actual * 0.55, deg_to_rad(-max_bank_deg), deg_to_rad(max_bank_deg))
	_bank = lerpf(_bank, desired_bank, 1.0 - exp(-6.5 * delta))

	global_basis = Basis.from_euler(Vector3(_pitch, _yaw, _bank), EULER_ORDER_YXZ)

	# Effortless arcade velocity: fly straight where the nose points!
	var forward := -global_basis.z
	var desired_vel := forward * air_speed

	if on_ground and air_speed >= 18.0 and _pitch > deg_to_rad(3.0):
		# Clean liftoff right off the battleship deck!
		_airborne = true
		desired_vel.y = maxf(desired_vel.y, 7.0)
	elif not on_ground:
		if air_speed >= 16.0:
			_airborne = true
		else:
			# Gently settle down when slowed down to land.
			desired_vel.y -= 5.0
	else:
		_airborne = false
		desired_vel.y = minf(desired_vel.y, -1.5)

	velocity = velocity.lerp(desired_vel, 1.0 - exp(-10.0 * delta))
	move_and_slide()

	# Smooth ocean floor guard: skim over the water instead of crashing/drowning.
	var water_y := _water_surface_y()
	if not is_nan(water_y) and global_position.y < water_y + 1.4:
		global_position.y = water_y + 1.4
		velocity.y = maxf(velocity.y, 2.5)
		_target_pitch = maxf(_target_pitch, deg_to_rad(6.0))
		_pitch = maxf(_pitch, deg_to_rad(4.0))

	# Auto-retract landing gear once clear of the deck.
	if not _manual_gear:
		var alt := global_position.y - (water_y if not is_nan(water_y) else 0.0)
		_gear_target = 0.0 if (_airborne and alt > 12.0) else 1.0
	gear_deployed = move_toward(gear_deployed, _gear_target, delta * 1.4)

	# Twin wing tracer guns (Left Mouse Button or Space).
	_fire_cooldown = maxf(_fire_cooldown - delta, 0.0)
	var firing := (Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED) or Input.is_action_pressed("jump")
	if firing and _fire_cooldown <= 0.0:
		_fire_cooldown = 0.085
		_check_gun_hit()
		_fire_guns.rpc(global_position, global_basis, velocity)


func _check_gun_hit() -> void:
	var forward := -global_basis.z
	var from := global_position + forward * 3.0
	var to := from + forward * gun_range
	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.exclude = [get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return
	var target: Object = hit.collider
	if target == null:
		return
	# Forward damage to another aircraft, Karen, or a ship that implements take_damage().
	if target.has_method("take_damage"):
		target.take_damage(gun_damage, pilot_id)
		_flash_hitmarker()
	elif target.has_meta("karen"):
		var karen_node: Object = target.get_meta("karen")
		if karen_node != null and karen_node.has_method("take_damage"):
			karen_node.take_damage(gun_damage, pilot_id)
			_flash_hitmarker()
	elif target.has_meta("ship"):
		var ship_node: Object = target.get_meta("ship")
		if ship_node != null and ship_node.has_method("take_damage"):
			ship_node.take_damage(gun_damage, pilot_id)
			_flash_hitmarker()


func _flash_hitmarker() -> void:
	if aim_reticle is Label:
		var lbl := aim_reticle as Label
		lbl.add_theme_color_override("font_color", Color(1.0, 0.25, 0.2, 1.0))
		var tw := lbl.create_tween()
		tw.tween_interval(0.1)
		tw.tween_callback(func(): lbl.add_theme_color_override("font_color", Color(1.0, 0.95, 0.65, 0.85)))


func _update_camera(delta: float) -> void:
	if _cockpit_view:
		return
	# Upright arcade chase camera anchored behind the plane's flight path (no disorienting roll!).
	var aim_basis := Basis.from_euler(Vector3(_pitch * 0.75, _yaw, 0.0), EULER_ORDER_YXZ)
	var desired_pos := global_position + aim_basis * Vector3(0.0, 2.8, 11.0)
	_chase_pos = _chase_pos.lerp(desired_pos, 1.0 - exp(-10.0 * delta))
	chase_camera.global_position = _chase_pos
	var look_target := global_position + (-global_basis.z) * 45.0 + Vector3.UP * 0.8
	chase_camera.look_at(look_target, Vector3.UP)
	var target_fov := lerpf(74.0, 94.0, clampf(air_speed / boost_speed, 0.0, 1.0))
	chase_camera.fov = lerpf(chase_camera.fov, target_fov, 1.0 - exp(-6.0 * delta))


func _update_prop_visuals(delta: float) -> void:
	if _prop_pivot == null:
		return
	var rpm_norm := throttle if pilot_id != 0 else 0.0
	var idle_spin := 12.0 if pilot_id != 0 else 0.0
	var spin_speed := idle_spin + rpm_norm * 58.0
	_prop_angle += spin_speed * delta
	_prop_pivot.rotation.z = _prop_angle

	if _prop_solid:
		_prop_solid.visible = rpm_norm < 0.3
	if _prop_blur:
		_prop_blur.visible = rpm_norm >= 0.3 and rpm_norm < 0.65
	if _prop_disc:
		_prop_disc.visible = rpm_norm >= 0.65


func _apply_gear_pose() -> void:
	var angle := deg_to_rad(85.0 * gear_deployed)
	if _left_gear:
		_left_gear.rotation.z = -angle
	if _right_gear:
		_right_gear.rotation.z = angle


func _update_damage_flash(delta: float) -> void:
	if _damage_flash > 0.0:
		_damage_flash = maxf(_damage_flash - delta * 1.4, 0.0)
		damage_flash_rect.visible = _damage_flash > 0.005 and _is_local_pilot()
		damage_flash_rect.color = Color(1.0, 0.15, 0.1, _damage_flash)
	else:
		damage_flash_rect.visible = false


func _update_damage_smoke(delta: float) -> void:
	var ratio := health / maxf(max_health, 1.0)
	if ratio >= 0.55:
		return
	_smoke_timer -= delta
	if _smoke_timer > 0.0:
		return
	_smoke_timer = 0.06 if ratio < 0.25 else 0.11
	var parent_node := get_parent()
	if parent_node == null:
		return
	var puff := MeshInstance3D.new()
	puff.mesh = _smoke_mesh
	var mat := StandardMaterial3D.new()
	var on_fire := ratio < 0.25 and randf() < 0.45
	mat.albedo_color = Color(1.0, 0.45, 0.12, 0.85) if on_fire else Color(0.18, 0.19, 0.21, 0.65)
	if on_fire:
		mat.emission_enabled = true
		mat.emission = Color(1.0, 0.4, 0.08)
		mat.emission_energy_multiplier = 3.0
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	puff.material_override = mat
	puff.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent_node.add_child(puff)
	puff.global_position = global_transform * Vector3(randf_range(-0.3, 0.3), 0.1, -1.6)
	var end_pos := puff.global_position + Vector3(randf_range(-1.2, 1.2), randf_range(0.5, 2.0), randf_range(-1.2, 1.2))
	var tw := puff.create_tween().set_parallel(true)
	tw.tween_property(puff, "global_position", end_pos, 0.9)
	tw.tween_property(puff, "scale", Vector3.ONE * 3.2, 0.9)
	tw.tween_property(mat, "albedo_color:a", 0.0, 0.9)
	tw.chain().tween_callback(puff.queue_free)


func _spawn_explosion(pos: Vector3) -> void:
	var parent_node := get_parent()
	if parent_node == null:
		return
	var flash := OmniLight3D.new()
	flash.light_color = Color(1.0, 0.55, 0.15)
	flash.light_energy = 16.0
	flash.omni_range = 45.0
	parent_node.add_child(flash)
	flash.global_position = pos
	var flash_tw := flash.create_tween()
	flash_tw.tween_property(flash, "light_energy", 0.0, 0.7)
	flash_tw.tween_callback(flash.queue_free)

	for i in range(10):
		var orb := MeshInstance3D.new()
		orb.mesh = _smoke_mesh
		var mat := StandardMaterial3D.new()
		var is_fire := i < 6
		mat.albedo_color = Color(1.0, 0.55, 0.12, 0.95) if is_fire else Color(0.15, 0.15, 0.16, 0.85)
		if is_fire:
			mat.emission_enabled = true
			mat.emission = Color(1.0, 0.45, 0.08)
			mat.emission_energy_multiplier = 4.5
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		orb.material_override = mat
		orb.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		parent_node.add_child(orb)
		orb.global_position = pos
		var dir := Vector3(randf_range(-1.0, 1.0), randf_range(-0.3, 1.0), randf_range(-1.0, 1.0)).normalized()
		var dur := randf_range(0.6, 1.2)
		var tw := orb.create_tween().set_parallel(true)
		tw.tween_property(orb, "global_position", pos + dir * randf_range(4.0, 11.0), dur)
		tw.tween_property(orb, "scale", Vector3.ONE * randf_range(3.0, 6.0), dur)
		tw.tween_property(mat, "albedo_color:a", 0.0, dur)
		tw.chain().tween_callback(orb.queue_free)


func _health_color(ratio: float) -> Color:
	if ratio > 0.6:
		return HP_COLOR_HIGH
	if ratio > 0.3:
		return HP_COLOR_MID
	return HP_COLOR_LOW


func _update_health_ui() -> void:
	var ratio := clampf(health / maxf(max_health, 1.0), 0.0, 1.0)
	var col := _health_color(ratio)

	# Show world-space health bar to non-pilots when damaged or occupied.
	if _world_hp_root:
		var show_world := (not is_destroyed) and (not _is_local_pilot()) and (ratio < 0.999 or pilot_id != 0)
		_world_hp_root.visible = show_world
		if show_world:
			_world_hp_fill.scale.x = maxf(ratio, 0.001)
			_world_hp_fill_mat.albedo_color = col

	if is_equal_approx(_last_displayed_hp, health):
		return
	_last_displayed_hp = health

	health_bar.max_value = max_health
	health_bar.value = health
	if _hp_fill_style:
		_hp_fill_style.bg_color = col
	health_label.text = "%d / %d" % [int(ceil(health)), int(round(max_health))]
	health_label.add_theme_color_override("font_color", col if ratio <= 0.3 else Color(0.92, 0.96, 1.0))


func _reset_to_deck() -> void:
	var ship := get_tree().get_first_node_in_group("ship") as Node3D
	if ship != null:
		global_transform = ship.global_transform * Transform3D(Basis.IDENTITY, Vector3(0.0, 7.8, -111.0))
	else:
		global_transform = _home_transform
	_sync_angles_from_basis()
	velocity = Vector3.ZERO
	air_speed = 0.0
	throttle = 0.0
	_airborne = false
	_manual_gear = false
	_gear_target = 1.0
	gear_deployed = 1.0
	if multiplayer == null or multiplayer.is_server():
		health = max_health
	_chase_pos = global_transform * Vector3(0.0, 3.4, 11.5)


func _keep_pilot_player_seated() -> void:
	var p := _get_player_node(pilot_id)
	if p:
		p.global_position = global_transform * Vector3(0.0, 0.1, 0.35)


func _update_hud_visibility() -> void:
	var piloting := _is_local_pilot() and not is_destroyed
	telemetry_panel.visible = piloting
	controls_label.visible = piloting
	aim_reticle.visible = piloting
	prompt_label.visible = false
	if _pilot_mesh:
		_pilot_mesh.visible = (not piloting) or (not _cockpit_view)


func _update_telemetry() -> void:
	var water_y := _water_surface_y()
	var alt := global_position.y - (water_y if not is_nan(water_y) else 0.0)
	var kts := air_speed * 1.94384
	var boost_tag := "  [BOOST]" if Input.is_action_pressed("sprint") else ""
	var gear_str := "DOWN" if gear_deployed > 0.5 else "UP"
	telemetry_label.text = "A6M2 ZERO%s   •   SPD %d kt   •   ALT %d m   •   GEAR %s" % [boost_tag, int(round(kts)), int(round(alt)), gear_str]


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
	if pilot_id != 0 or is_destroyed:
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
	health_sync.set_multiplayer_authority(1)
	var p := _get_player_node(peer_id)
	if p and p.has_method("set_piloting_aircraft"):
		p.set_piloting_aircraft(self, true)
	if _is_local_pilot():
		_sync_angles_from_basis()
		_cockpit_view = false
		_chase_pos = global_transform * Vector3(0.0, 3.4, 11.5)
		chase_camera.global_position = _chase_pos
		_activate_pilot_camera()
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	_update_health_ui()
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
	_airborne = false
	set_multiplayer_authority(1)
	health_sync.set_multiplayer_authority(1)
	var p := _get_player_node(peer_id)
	if p:
		p.global_position = exit_pos
		if p.has_method("set_piloting_aircraft"):
			p.set_piloting_aircraft(null, false)
	if was_local:
		_cockpit_view = false
	_update_health_ui()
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
		var speed_vec := plane_vel + forward * 260.0
		var tween := bolt.create_tween()
		tween.tween_property(bolt, "global_position", bolt.global_position + speed_vec * 1.4, 1.4)
		tween.tween_callback(bolt.queue_free)
