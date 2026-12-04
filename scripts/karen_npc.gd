extends Node3D
## Karen NPC sitting on the Battleship deck who constantly complains in
## multiplayer-synced audio loops, glares at nearby players, and can be shot
## down with the Hotdog Gun or A6M2 Zero (respawning after 25s of peace!).
##
## Combat API:
##   karen.take_damage(amount, attacker_peer_id)  # Safe to call from any peer

signal health_changed(current: float, max_hp: float)
signal killed(attacker_peer_id: int)

const VOICELINE_PATHS: PackedStringArray = [
	"res://assets/audio/karen_1.ogg",
	"res://assets/audio/karen_2.ogg",
	"res://assets/audio/karen_3.ogg",
	"res://assets/audio/karen_4.ogg",
]

const HP_COLOR_HIGH := Color(0.35, 1.0, 0.45)
const HP_COLOR_MID := Color(1.0, 0.75, 0.2)
const HP_COLOR_LOW := Color(1.0, 0.3, 0.25)

@export var min_pause_seconds := 1.8
@export var max_pause_seconds := 4.2
@export var stare_range := 24.0
@export var max_health := 100.0
@export var respawn_delay := 25.0
## Local offset on the Battleship deck so she rides along wherever the ship sails.
@export var deck_offset := Vector3(4.2, 5.8, -104.5)

## Replicated state (server-authoritative via MultiplayerSynchronizer)
var health: float = 100.0
var is_dead: bool = false

@onready var visual_pivot: Node3D = $VisualPivot
@onready var body_collider: AnimatableBody3D = $Body
@onready var collision_shape: CollisionShape3D = $Body/CollisionShape3D
@onready var voice_player: AudioStreamPlayer3D = $VoicePlayer

var _voicelines: Array[AudioStream] = []
var _last_idx := -1
var _next_line_timer := 2.0
var _talking := false
var _talk_elapsed := 0.0
var _talk_duration := 3.0
var _base_visual_y := 0.0
var _ship: Node3D = null
var _hit_recoil := 0.0
var _respawn_timer := 0.0

var _smoke_mesh: SphereMesh
var _world_hp_root: Node3D
var _world_hp_fill: MeshInstance3D
var _world_hp_fill_mat: StandardMaterial3D
const WORLD_HP_WIDTH := 1.4


func _ready() -> void:
	add_to_group("karen_npc")
	health = max_health
	body_collider.set_meta("karen", self)
	_base_visual_y = visual_pivot.position.y

	for path in VOICELINE_PATHS:
		var s := load(path) as AudioStream
		if s != null:
			_voicelines.append(s)

	_smoke_mesh = SphereMesh.new()
	_smoke_mesh.radius = 0.25
	_smoke_mesh.height = 0.5
	_smoke_mesh.radial_segments = 8
	_smoke_mesh.rings = 4

	_build_world_health_bar()
	_update_health_bar()

	_next_line_timer = randf_range(1.5, 3.0)
	_attach_to_ship.call_deferred()


func _build_world_health_bar() -> void:
	_world_hp_root = Node3D.new()
	_world_hp_root.name = "KarenHealthBar"
	_world_hp_root.position = Vector3(0.0, 2.35, 0.0)
	add_child(_world_hp_root)

	var bg_mesh := QuadMesh.new()
	bg_mesh.size = Vector2(WORLD_HP_WIDTH + 0.1, 0.2)
	var bg_mat := StandardMaterial3D.new()
	bg_mat.albedo_color = Color(0.04, 0.07, 0.1, 0.8)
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
	fill_mesh.size = Vector2(WORLD_HP_WIDTH, 0.12)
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


func _attach_to_ship() -> void:
	_ship = get_tree().get_first_node_in_group("ship") as Node3D
	if _ship != null:
		global_transform = _ship.global_transform * Transform3D(Basis.IDENTITY, deck_offset)


## Public combat API — safe to call from any peer (host applies it).
func take_damage(amount: float, attacker_peer_id: int = 0) -> void:
	if amount <= 0.0 or is_dead:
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
	if is_dead or amount <= 0.0:
		return
	health = clampf(health - amount, 0.0, max_health)
	_on_damaged_fx.rpc(health, max_health)
	if health <= 0.0:
		_kill_server(attacker_peer_id)


func _kill_server(attacker_peer_id: int) -> void:
	if is_dead:
		return
	is_dead = true
	_talking = false
	_respawn_timer = respawn_delay
	_on_killed_fx.rpc(global_position + Vector3(0.0, 1.1, 0.0), attacker_peer_id)


func _respawn_server() -> void:
	is_dead = false
	health = max_health
	_talking = false
	_next_line_timer = 1.5
	_on_respawned_fx.rpc()


@rpc("any_peer", "call_local", "reliable")
func _on_damaged_fx(new_health: float, new_max: float) -> void:
	var sender := multiplayer.get_remote_sender_id() if multiplayer != null else 0
	if sender != 0 and sender != 1:
		return
	health = new_health
	_hit_recoil = 1.0
	health_changed.emit(new_health, new_max)
	_update_health_bar()


@rpc("any_peer", "call_local", "reliable")
func _on_killed_fx(boom_pos: Vector3, attacker_peer_id: int) -> void:
	var sender := multiplayer.get_remote_sender_id() if multiplayer != null else 0
	if sender != 0 and sender != 1:
		return
	is_dead = true
	health = 0.0
	_talking = false
	voice_player.stop()
	_set_alive(false)
	_spawn_defeat_burst(boom_pos)
	killed.emit(attacker_peer_id)
	_update_health_bar()


@rpc("any_peer", "call_local", "reliable")
func _on_respawned_fx() -> void:
	var sender := multiplayer.get_remote_sender_id() if multiplayer != null else 0
	if sender != 0 and sender != 1:
		return
	is_dead = false
	health = max_health
	_set_alive(true)
	health_changed.emit(health, max_health)
	_update_health_bar()


func _set_alive(alive: bool) -> void:
	visual_pivot.visible = alive
	collision_shape.disabled = not alive
	if _world_hp_root:
		_world_hp_root.visible = alive and (health < max_health - 0.01)


func _process(delta: float) -> void:
	if visual_pivot.visible != (not is_dead):
		_set_alive(not is_dead)

	# Stay planted on the Battleship deck as it sails and turns.
	if _ship == null or not is_instance_valid(_ship):
		_ship = get_tree().get_first_node_in_group("ship") as Node3D
	if _ship != null:
		global_transform = _ship.global_transform * Transform3D(Basis.IDENTITY, deck_offset)

	_update_health_bar()

	if is_dead:
		if multiplayer == null or multiplayer.is_server():
			_respawn_timer -= delta
			if _respawn_timer <= 0.0:
				_respawn_server()
		return

	# Host schedules nonstop complaining whenever players are in-game.
	if multiplayer == null or multiplayer.is_server():
		if get_tree().get_nodes_in_group("player").size() > 0:
			if _talking:
				_talk_elapsed += delta
				if _talk_elapsed >= _talk_duration:
					_talking = false
					_next_line_timer = randf_range(min_pause_seconds, max_pause_seconds)
			else:
				_next_line_timer -= delta
				if _next_line_timer <= 0.0 and not _voicelines.is_empty():
					var idx := _pick_next_index()
					var pitch := randf_range(0.96, 1.05)
					_speak.rpc(idx, pitch)

	# Glare smoothly at the closest player on deck.
	_face_nearest_player(delta)

	_hit_recoil = maxf(_hit_recoil - delta * 5.0, 0.0)

	# Angry rant bounce & head-wag while complaining, plus knockback wobble when hit!
	if voice_player.playing or _talking or _hit_recoil > 0.01:
		var t := Time.get_ticks_msec() / 1000.0
		var talk_amp := 1.0 if (voice_player.playing or _talking) else 0.0
		visual_pivot.position.y = _base_visual_y + absf(sin(t * 7.5)) * 0.06 * talk_amp + _hit_recoil * 0.12
		visual_pivot.rotation.z = sin(t * 11.0) * 0.07 * talk_amp + sin(t * 42.0) * 0.2 * _hit_recoil
		visual_pivot.rotation.x = sin(t * 6.0) * 0.04 * talk_amp - _hit_recoil * 0.28
	else:
		visual_pivot.position.y = lerpf(visual_pivot.position.y, _base_visual_y, clampf(delta * 8.0, 0.0, 1.0))
		visual_pivot.rotation.z = lerpf(visual_pivot.rotation.z, 0.0, clampf(delta * 8.0, 0.0, 1.0))
		visual_pivot.rotation.x = lerpf(visual_pivot.rotation.x, 0.0, clampf(delta * 8.0, 0.0, 1.0))


func _pick_next_index() -> int:
	if _voicelines.size() <= 1:
		return 0
	var idx := randi() % _voicelines.size()
	if idx == _last_idx:
		idx = (idx + 1 + (randi() % (_voicelines.size() - 1))) % _voicelines.size()
	_last_idx = idx
	return idx


@rpc("authority", "call_local", "reliable")
func _speak(idx: int, pitch_scale: float) -> void:
	if is_dead or idx < 0 or idx >= _voicelines.size():
		return
	var stream := _voicelines[idx]
	voice_player.stream = stream
	voice_player.pitch_scale = pitch_scale
	voice_player.play()
	_talking = true
	_talk_elapsed = 0.0
	_talk_duration = (stream.get_length() / maxf(pitch_scale, 0.5)) + 0.15


func _face_nearest_player(delta: float) -> void:
	var best_pos := Vector3.ZERO
	var best_dist := stare_range
	var found := false
	for p in get_tree().get_nodes_in_group("player"):
		if p is Node3D:
			var d := global_position.distance_to((p as Node3D).global_position)
			if d < best_dist:
				best_dist = d
				best_pos = (p as Node3D).global_position
				found = true
	if not found:
		return
	var local_target := to_local(best_pos)
	var target_yaw := atan2(local_target.x, local_target.z)
	visual_pivot.rotation.y = lerp_angle(visual_pivot.rotation.y, target_yaw, clampf(delta * 4.5, 0.0, 1.0))


func _update_health_bar() -> void:
	if _world_hp_root == null:
		return
	var ratio := clampf(health / maxf(max_health, 1.0), 0.0, 1.0)
	var show_bar := (not is_dead) and (ratio < 0.999)
	_world_hp_root.visible = show_bar
	if not show_bar:
		return
	_world_hp_fill.scale.x = maxf(ratio, 0.001)
	if ratio > 0.6:
		_world_hp_fill_mat.albedo_color = HP_COLOR_HIGH
	elif ratio > 0.3:
		_world_hp_fill_mat.albedo_color = HP_COLOR_MID
	else:
		_world_hp_fill_mat.albedo_color = HP_COLOR_LOW


func _spawn_defeat_burst(pos: Vector3) -> void:
	var parent_node := get_parent()
	if parent_node == null:
		return
	for i in range(10):
		var orb := MeshInstance3D.new()
		orb.mesh = _smoke_mesh
		var mat := StandardMaterial3D.new()
		# Ketchup-red & mustard-yellow splat burst!
		var is_mustard := (i % 2 == 0)
		mat.albedo_color = Color(1.0, 0.82, 0.15, 0.95) if is_mustard else Color(0.92, 0.18, 0.12, 0.95)
		mat.emission_enabled = true
		mat.emission = mat.albedo_color
		mat.emission_energy_multiplier = 2.0
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		orb.material_override = mat
		orb.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		parent_node.add_child(orb)
		orb.global_position = pos
		var dir := Vector3(randf_range(-1.0, 1.0), randf_range(0.2, 1.3), randf_range(-1.0, 1.0)).normalized()
		var dur := randf_range(0.55, 1.05)
		var tw := orb.create_tween().set_parallel(true)
		tw.tween_property(orb, "global_position", pos + dir * randf_range(1.5, 4.0), dur)
		tw.tween_property(orb, "scale", Vector3.ONE * randf_range(1.5, 3.0), dur)
		tw.tween_property(mat, "albedo_color:a", 0.0, dur)
		tw.chain().tween_callback(orb.queue_free)
