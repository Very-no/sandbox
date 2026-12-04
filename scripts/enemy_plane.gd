class_name EnemyPlane
extends CharacterBody3D
## Respawning AI enemy fighter with multiplayer sync, voicelines, health bar,
## and attack runs against the player's A6M2 Zero and the Battleship.
##
## Combat API:
##   enemy.take_damage(amount, attacker_peer_id)  # Safe to call from any peer

signal health_changed(current: float, max_hp: float)
signal destroyed(attacker_peer_id: int)

const VOICELINE_PATHS: PackedStringArray = [
	"res://assets/audio/enemy_plane_voiceline_1.ogg",
	"res://assets/audio/enemy_plane_voiceline_2.ogg",
]

const HP_COLOR_HIGH := Color(1.0, 0.35, 0.28)
const HP_COLOR_MID := Color(1.0, 0.65, 0.2)
const HP_COLOR_LOW := Color(1.0, 0.9, 0.25)

## Shared cooldown across all enemies so voicelines don't talk over each other.
static var _last_voiceline_msec := -999999

@export_group("Flight AI")
@export var slot_index := 0
@export var cruise_speed := 46.0
@export var attack_speed := 58.0
@export var turn_rate := 1.65
@export var orbit_radius := 210.0
@export var preferred_altitude := 65.0
@export var min_altitude := 26.0
@export var engage_range := 310.0

@export_group("Combat & Health")
@export var max_health := 80.0
@export var gun_damage := 6.0
@export var fire_interval := 0.22
@export var respawn_delay := 8.0

## Replicated state (server-authoritative via MultiplayerSynchronizer)
var health: float = 80.0
var is_destroyed: bool = false

var _yaw := 0.0
var _pitch := 0.0
var _bank := 0.0
var _ai_state := 0  # 0 = patrol/orbit, 1 = attack run, 2 = break away
var _state_timer := 0.0
var _orbit_angle := 0.0
var _orbit_dir := 1.0
var _fire_cooldown := 0.0
var _smoke_timer := 0.0
var _respawn_timer := 0.0
var _hit_flash_timer := 0.0

@onready var model_root: Node3D = $Model
@onready var hitbox: CollisionShape3D = $Hitbox
@onready var voice_player: AudioStreamPlayer3D = $VoicePlayer
@onready var muzzle_light: OmniLight3D = $MuzzleLight

var _voicelines: Array[AudioStream] = []
var _tracer_mesh: BoxMesh
var _tracer_mat: StandardMaterial3D
var _smoke_mesh: SphereMesh
var _world_hp_root: Node3D
var _world_hp_fill: MeshInstance3D
var _world_hp_fill_mat: StandardMaterial3D
const WORLD_HP_WIDTH := 5.6


func _ready() -> void:
	add_to_group("enemy_aircraft")
	health = max_health
	_orbit_angle = float(slot_index) * (TAU / 6.0)
	_orbit_dir = 1.0 if (slot_index % 2 == 0) else -1.0
	_state_timer = randf_range(3.0, 9.0)

	for path in VOICELINE_PATHS:
		var s := load(path) as AudioStream
		if s != null:
			_voicelines.append(s)

	_tracer_mesh = BoxMesh.new()
	_tracer_mesh.size = Vector3(0.14, 0.14, 3.2)
	_tracer_mat = StandardMaterial3D.new()
	_tracer_mat.albedo_color = Color(1.0, 0.25, 0.2)
	_tracer_mat.emission_enabled = true
	_tracer_mat.emission = Color(1.0, 0.18, 0.12)
	_tracer_mat.emission_energy_multiplier = 6.5
	_tracer_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	_smoke_mesh = SphereMesh.new()
	_smoke_mesh.radius = 0.55
	_smoke_mesh.height = 1.1
	_smoke_mesh.radial_segments = 8
	_smoke_mesh.rings = 4

	_build_world_health_bar()
	_spawn_at_perimeter()
	_update_health_bar()


func _build_world_health_bar() -> void:
	_world_hp_root = Node3D.new()
	_world_hp_root.name = "EnemyHealthBar"
	_world_hp_root.position = Vector3(0.0, 5.2, 0.0)
	add_child(_world_hp_root)

	var bg_mesh := QuadMesh.new()
	bg_mesh.size = Vector2(WORLD_HP_WIDTH + 0.24, 0.52)
	var bg_mat := StandardMaterial3D.new()
	bg_mat.albedo_color = Color(0.06, 0.04, 0.05, 0.8)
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
	fill_mesh.size = Vector2(WORLD_HP_WIDTH, 0.34)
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


## Public combat API — safe to call from any peer (host applies it).
func take_damage(amount: float, attacker_peer_id: int = 0) -> void:
	if amount <= 0.0 or is_destroyed:
		return
	if multiplayer != null and not multiplayer.is_server():
		request_damage.rpc_id(1, amount, attacker_peer_id)
		return
	_apply_damage_server(amount, attacker_peer_id)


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
	elif randf() < 0.08:
		_maybe_play_voiceline_server(false)


func _destroy_server(attacker_peer_id: int) -> void:
	if is_destroyed:
		return
	is_destroyed = true
	_respawn_timer = respawn_delay
	var boom_pos := global_position
	if randf() < 0.45:
		_maybe_play_voiceline_server(true)
	_on_destroyed_fx.rpc(boom_pos, attacker_peer_id)


func _respawn_server() -> void:
	is_destroyed = false
	health = max_health
	_ai_state = 0
	_state_timer = randf_range(3.0, 7.0)
	_spawn_at_perimeter()
	_on_respawned_fx.rpc()


@rpc("any_peer", "call_local", "reliable")
func _on_damaged_fx(new_health: float, new_max: float) -> void:
	var sender := multiplayer.get_remote_sender_id() if multiplayer != null else 0
	if sender != 0 and sender != 1:
		return
	health = new_health
	_hit_flash_timer = 0.08
	health_changed.emit(new_health, new_max)
	_update_health_bar()


@rpc("any_peer", "call_local", "reliable")
func _on_destroyed_fx(boom_pos: Vector3, attacker_peer_id: int) -> void:
	var sender := multiplayer.get_remote_sender_id() if multiplayer != null else 0
	if sender != 0 and sender != 1:
		return
	is_destroyed = true
	health = 0.0
	_set_active(false)
	_spawn_explosion(boom_pos)
	destroyed.emit(attacker_peer_id)
	_update_health_bar()


@rpc("any_peer", "call_local", "reliable")
func _on_respawned_fx() -> void:
	var sender := multiplayer.get_remote_sender_id() if multiplayer != null else 0
	if sender != 0 and sender != 1:
		return
	is_destroyed = false
	health = max_health
	_set_active(true)
	health_changed.emit(health, max_health)
	_update_health_bar()


func _set_active(active: bool) -> void:
	model_root.visible = active
	hitbox.disabled = not active
	if _world_hp_root:
		_world_hp_root.visible = active


func _physics_process(delta: float) -> void:
	if model_root.visible != (not is_destroyed):
		_set_active(not is_destroyed)

	_update_health_bar()

	if _hit_flash_timer > 0.0:
		_hit_flash_timer -= delta
		muzzle_light.visible = true
	else:
		muzzle_light.visible = false

	if is_destroyed:
		if multiplayer == null or multiplayer.is_server():
			_respawn_timer -= delta
			if _respawn_timer <= 0.0:
				_respawn_server()
		return

	_update_damage_smoke(delta)

	if multiplayer == null or multiplayer.is_server():
		_ai_step(delta)


func _ai_step(delta: float) -> void:
	var anchor := _battleship_position()
	var target_node := _pick_target()
	var target_pos := anchor + Vector3(0.0, 22.0, 0.0)
	if target_node != null:
		target_pos = target_node.global_position
		if target_node.is_in_group("ship"):
			target_pos += Vector3(0.0, 14.0, 0.0)

	_state_timer -= delta
	var dist_to_target := global_position.distance_to(target_pos)

	# State transitions: 0 = orbit, 1 = attack run, 2 = break away
	if _ai_state == 0:
		if _state_timer <= 0.0 and get_tree().get_nodes_in_group("player").size() > 0:
			_ai_state = 1
			_state_timer = randf_range(7.0, 12.0)
			if randf() < 0.12:
				_maybe_play_voiceline_server(false)
	elif _ai_state == 1:
		if dist_to_target < 65.0 or _state_timer <= 0.0:
			_ai_state = 2
			_state_timer = randf_range(4.0, 6.5)
	elif _ai_state == 2:
		if _state_timer <= 0.0:
			_ai_state = 0
			_state_timer = randf_range(2.5, 6.0)

	# Compute desired waypoint based on AI state
	var desired_point: Vector3
	var speed := cruise_speed
	if _ai_state == 1:
		speed = attack_speed
		# Lead slightly ahead of moving targets
		desired_point = target_pos
		if target_node is CharacterBody3D:
			desired_point += (target_node as CharacterBody3D).velocity * 0.45
	elif _ai_state == 2:
		speed = attack_speed
		var away := (global_position - anchor)
		away.y = 0.0
		if away.length_squared() < 1.0:
			away = Vector3.FORWARD
		desired_point = anchor + away.normalized() * (orbit_radius + 90.0) + Vector3(0.0, preferred_altitude + 25.0, 0.0)
	else:
		_orbit_angle += _orbit_dir * (cruise_speed / maxf(orbit_radius, 80.0)) * delta
		var alt_wave := sin(_orbit_angle * 2.0 + float(slot_index)) * 14.0
		desired_point = anchor + Vector3(
			cos(_orbit_angle) * orbit_radius,
			preferred_altitude + alt_wave,
			sin(_orbit_angle) * orbit_radius
		)

	# Never dive below safe water clearance
	var water_y := _water_surface_y()
	var floor_alt := (water_y if not is_nan(water_y) else 0.0) + min_altitude
	desired_point.y = maxf(desired_point.y, floor_alt)

	# Steer smoothly toward desired_point with banking
	var to_dest := desired_point - global_position
	var flat_dist := maxf(Vector2(to_dest.x, to_dest.z).length(), 0.001)
	var desired_yaw := atan2(-to_dest.x, -to_dest.z)
	var desired_pitch := clampf(atan2(to_dest.y, flat_dist), deg_to_rad(-42.0), deg_to_rad(42.0))

	var prev_yaw := _yaw
	var yaw_diff := angle_difference(_yaw, desired_yaw)
	_yaw += clampf(yaw_diff, -turn_rate * delta, turn_rate * delta)
	_pitch = lerpf(_pitch, desired_pitch, clampf(delta * 2.8, 0.0, 1.0))

	var yaw_rate_actual := angle_difference(prev_yaw, _yaw) / maxf(delta, 0.001)
	var desired_bank := clampf(yaw_rate_actual * 0.6, deg_to_rad(-52.0), deg_to_rad(52.0))
	_bank = lerpf(_bank, desired_bank, clampf(delta * 4.5, 0.0, 1.0))

	global_basis = Basis.from_euler(Vector3(_pitch, _yaw, _bank), EULER_ORDER_YXZ)
	var forward := -global_basis.z
	global_position += forward * speed * delta

	if global_position.y < floor_alt:
		global_position.y = floor_alt

	# Fire red tracers when lined up on target during an attack run!
	_fire_cooldown = maxf(_fire_cooldown - delta, 0.0)
	if _ai_state == 1 and target_node != null and dist_to_target <= engage_range and _fire_cooldown <= 0.0:
		var dir_to_target := (target_pos - global_position).normalized()
		if forward.dot(dir_to_target) > 0.94:
			_fire_cooldown = fire_interval
			_fire_at_target(target_node, target_pos)


func _fire_at_target(target_node: Node3D, target_pos: Vector3) -> void:
	# Slight arcade inaccuracy so dogfights feel exciting rather than aimbot-unfair.
	var aim_dir := (target_pos - global_position).normalized()
	var spread := Vector3(randf_range(-0.035, 0.035), randf_range(-0.035, 0.035), randf_range(-0.035, 0.035))
	var shot_dir := (aim_dir + spread).normalized()
	_fire_enemy_guns.rpc(global_position, shot_dir)

	# Raycast along shot_dir to deal real damage to player aircraft or ship.
	var from := global_position + shot_dir * 6.0
	var to := from + shot_dir * (engage_range + 40.0)
	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.exclude = [get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return
	var col: Object = hit.collider
	if col == null or col.is_in_group("enemy_aircraft"):
		return
	if col.has_method("take_damage"):
		col.take_damage(gun_damage, 0)
	elif col.has_meta("ship"):
		var ship_obj: Object = col.get_meta("ship")
		if ship_obj != null and ship_obj.has_method("take_damage"):
			ship_obj.take_damage(gun_damage, 0)


func _pick_target() -> Node3D:
	# Even slots prioritize active player aircraft; odd slots alternate between Zero and Battleship.
	var best_aircraft: Node3D = null
	for ac in get_tree().get_nodes_in_group("aircraft"):
		if ac is Node3D and ac.get("pilot_id") != 0 and not ac.get("is_destroyed"):
			best_aircraft = ac as Node3D
			break
	if best_aircraft != null and (slot_index % 2 == 0 or randf() < 0.65):
		return best_aircraft
	var ship := get_tree().get_first_node_in_group("ship") as Node3D
	if ship != null:
		return ship
	return best_aircraft


func _spawn_at_perimeter() -> void:
	var anchor := _battleship_position()
	var angle := float(slot_index) * (TAU / 6.0) + randf_range(-0.35, 0.35)
	var radius := orbit_radius + randf_range(40.0, 110.0)
	var alt := preferred_altitude + randf_range(-10.0, 28.0)
	global_position = anchor + Vector3(cos(angle) * radius, alt, sin(angle) * radius)
	var to_anchor := anchor - global_position
	_yaw = atan2(-to_anchor.x, -to_anchor.z)
	_pitch = 0.0
	_bank = 0.0
	global_basis = Basis.from_euler(Vector3(_pitch, _yaw, _bank), EULER_ORDER_YXZ)


func _battleship_position() -> Vector3:
	var ship := get_tree().get_first_node_in_group("ship") as Node3D
	if ship != null:
		return ship.global_position
	return Vector3(40.0, 0.0, -6.0)


func _water_surface_y() -> float:
	for water in get_tree().get_nodes_in_group("water"):
		if water.has_method("surface_height"):
			return water.surface_height()
	return NAN


func _maybe_play_voiceline_server(is_death: bool) -> void:
	if _voicelines.is_empty():
		return
	var now := Time.get_ticks_msec()
	var cooldown_ms := 10000 if is_death else 24000
	if (now - _last_voiceline_msec) < cooldown_ms:
		return
	_last_voiceline_msec = now
	var idx := randi() % _voicelines.size()
	var pitch := randf_range(0.92, 1.08)
	_play_voiceline.rpc(idx, pitch)


@rpc("any_peer", "call_local", "unreliable")
func _play_voiceline(idx: int, pitch_scale: float) -> void:
	if idx < 0 or idx >= _voicelines.size():
		return
	voice_player.stream = _voicelines[idx]
	voice_player.pitch_scale = pitch_scale
	voice_player.play()


@rpc("any_peer", "call_local", "unreliable")
func _fire_enemy_guns(origin: Vector3, shot_dir: Vector3) -> void:
	_hit_flash_timer = 0.04
	var parent_node := get_parent()
	if parent_node == null:
		return
	var basis_dir := Basis.looking_at(shot_dir, Vector3.UP)
	for side in [-2.2, 2.2]:
		var bolt := MeshInstance3D.new()
		bolt.mesh = _tracer_mesh
		bolt.material_override = _tracer_mat
		bolt.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		parent_node.add_child(bolt)
		bolt.global_position = origin + basis_dir * Vector3(side, -0.2, -2.5)
		bolt.global_basis = basis_dir
		var tw := bolt.create_tween()
		tw.tween_property(bolt, "global_position", bolt.global_position + shot_dir * 320.0, 1.2)
		tw.tween_callback(bolt.queue_free)


func _update_health_bar() -> void:
	if _world_hp_root == null:
		return
	_world_hp_root.visible = not is_destroyed
	if is_destroyed:
		return
	var ratio := clampf(health / maxf(max_health, 1.0), 0.0, 1.0)
	_world_hp_fill.scale.x = maxf(ratio, 0.001)
	if ratio > 0.55:
		_world_hp_fill_mat.albedo_color = HP_COLOR_HIGH
	elif ratio > 0.25:
		_world_hp_fill_mat.albedo_color = HP_COLOR_MID
	else:
		_world_hp_fill_mat.albedo_color = HP_COLOR_LOW


func _update_damage_smoke(delta: float) -> void:
	var ratio := health / maxf(max_health, 1.0)
	if ratio >= 0.55:
		return
	_smoke_timer -= delta
	if _smoke_timer > 0.0:
		return
	_smoke_timer = 0.07 if ratio < 0.25 else 0.13
	var parent_node := get_parent()
	if parent_node == null:
		return
	var puff := MeshInstance3D.new()
	puff.mesh = _smoke_mesh
	var mat := StandardMaterial3D.new()
	var on_fire := ratio < 0.25 and randf() < 0.45
	mat.albedo_color = Color(1.0, 0.45, 0.12, 0.85) if on_fire else Color(0.16, 0.16, 0.18, 0.65)
	if on_fire:
		mat.emission_enabled = true
		mat.emission = Color(1.0, 0.4, 0.08)
		mat.emission_energy_multiplier = 3.0
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	puff.material_override = mat
	puff.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent_node.add_child(puff)
	puff.global_position = global_position
	var tw := puff.create_tween().set_parallel(true)
	tw.tween_property(puff, "global_position", puff.global_position + Vector3(randf_range(-1.5, 1.5), randf_range(0.5, 2.5), randf_range(-1.5, 1.5)), 0.9)
	tw.tween_property(puff, "scale", Vector3.ONE * 3.5, 0.9)
	tw.tween_property(mat, "albedo_color:a", 0.0, 0.9)
	tw.chain().tween_callback(puff.queue_free)


func _spawn_explosion(pos: Vector3) -> void:
	var parent_node := get_parent()
	if parent_node == null:
		return
	var flash := OmniLight3D.new()
	flash.light_color = Color(1.0, 0.5, 0.12)
	flash.light_energy = 18.0
	flash.omni_range = 55.0
	parent_node.add_child(flash)
	flash.global_position = pos
	var flash_tw := flash.create_tween()
	flash_tw.tween_property(flash, "light_energy", 0.0, 0.75)
	flash_tw.tween_callback(flash.queue_free)

	for i in range(10):
		var orb := MeshInstance3D.new()
		orb.mesh = _smoke_mesh
		var mat := StandardMaterial3D.new()
		var is_fire := i < 6
		mat.albedo_color = Color(1.0, 0.55, 0.12, 0.95) if is_fire else Color(0.14, 0.14, 0.16, 0.85)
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
		var dur := randf_range(0.65, 1.25)
		var tw := orb.create_tween().set_parallel(true)
		tw.tween_property(orb, "global_position", pos + dir * randf_range(5.0, 14.0), dur)
		tw.tween_property(orb, "scale", Vector3.ONE * randf_range(3.5, 7.0), dur)
		tw.tween_property(mat, "albedo_color:a", 0.0, dur)
		tw.chain().tween_callback(orb.queue_free)
