extends Node3D
## Multiplayer-synced Schemer "-500" event:
## Once per 2-minute window (at a random time chosen by the host, never
## overlapping with RedBirdEvent or any other node in "popup_events"), the
## Schemer pops up directly in front of every active player's camera, plays
## either minus_500_1 or minus_500_2, and finishes with a cash register ding
## and floating "-500" popup!

const VOICE_PATHS: PackedStringArray = [
	"res://assets/audio/minus_500_1.ogg",
	"res://assets/audio/minus_500_2.ogg",
]
const REGISTER_PATH := "res://assets/audio/cash_register.ogg"

@export var window_seconds := 120.0
@export var min_delay_seconds := 10.0
## Minimum quiet gap (seconds) after another popup event finishes before this one can fire.
@export var event_gap_seconds := 4.0
@export var distance_from_camera := 2.35
@export var schemer_scale := 0.9

@onready var schemer_pivot: Node3D = $SchemerPivot
@onready var schemer_model: Node3D = $SchemerPivot/Model
@onready var voice_player: AudioStreamPlayer = $VoicePlayer
@onready var register_player: AudioStreamPlayer = $RegisterPlayer
@onready var minus_label: Label = $PopupHUD/MinusLabel

var _voice_streams: Array[AudioStream] = []
var _register_stream: AudioStream
var _window_elapsed := 0.0
var _trigger_at := 0.0
var _triggered_this_window := false
var _showing := false
var _show_elapsed := 0.0
var _voice_duration := 7.1
var _register_duration := 2.1
var _active_duration := 9.5
var _register_played := false
var _server_active_timer := 0.0
var _last_ended_msec := -999999
var _pop_scale := 0.0
var _coin_mesh: CylinderMesh


func _ready() -> void:
	add_to_group("popup_events")
	schemer_pivot.visible = false
	schemer_pivot.top_level = true
	minus_label.visible = false

	for path in VOICE_PATHS:
		var stream := load(path) as AudioStream
		if stream != null:
			_voice_streams.append(stream)
	_register_stream = load(REGISTER_PATH) as AudioStream
	if _register_stream != null:
		register_player.stream = _register_stream
		_register_duration = maxf(_register_stream.get_length(), 1.2)

	_coin_mesh = CylinderMesh.new()
	_coin_mesh.top_radius = 0.12
	_coin_mesh.bottom_radius = 0.12
	_coin_mesh.height = 0.03
	_coin_mesh.radial_segments = 12

	_roll_next_window()


func _roll_next_window() -> void:
	_window_elapsed = 0.0
	_triggered_this_window = false
	var max_delay := maxf(min_delay_seconds + 1.0, window_seconds - 12.0)
	_trigger_at = randf_range(min_delay_seconds, max_delay)


func is_popup_active() -> bool:
	return _showing or _server_active_timer > 0.0


func seconds_since_ended() -> float:
	if is_popup_active():
		return 0.0
	return (Time.get_ticks_msec() - _last_ended_msec) / 1000.0


func _another_popup_busy() -> bool:
	for ev in get_tree().get_nodes_in_group("popup_events"):
		if ev == self:
			continue
		if ev.has_method("is_popup_active") and ev.is_popup_active():
			return true
		if ev.has_method("seconds_since_ended") and ev.seconds_since_ended() < event_gap_seconds:
			return true
	return false


func _process(delta: float) -> void:
	if _server_active_timer > 0.0:
		_server_active_timer = maxf(_server_active_timer - delta, 0.0)
		if _server_active_timer <= 0.0 and not _showing:
			_last_ended_msec = Time.get_ticks_msec()

	# Server schedules one random appearance per 2-minute window while players are in-game.
	if multiplayer != null and multiplayer.is_server():
		if get_tree().get_nodes_in_group("player").size() > 0:
			_window_elapsed += delta
			if not _triggered_this_window and _window_elapsed >= _trigger_at and not _another_popup_busy():
				_triggered_this_window = true
				var idx := randi() % maxi(_voice_streams.size(), 1)
				_trigger_appearance.rpc(idx)
			if _window_elapsed >= window_seconds and _triggered_this_window and not is_popup_active():
				_roll_next_window()
		else:
			_window_elapsed = 0.0

	if _showing:
		_update_active_appearance(delta)


## Public helper to trigger the event immediately (respects mutual exclusion unless forced).
func trigger_now(force := false) -> bool:
	if not force and _another_popup_busy():
		return false
	var idx := randi() % maxi(_voice_streams.size(), 1)
	if multiplayer != null and multiplayer.is_server():
		_trigger_appearance.rpc(idx)
	else:
		_trigger_appearance(idx)
	return true


@rpc("authority", "call_local", "reliable")
func _trigger_appearance(voice_idx: int) -> void:
	var stream: AudioStream = null
	if voice_idx >= 0 and voice_idx < _voice_streams.size():
		stream = _voice_streams[voice_idx]
	_voice_duration = stream.get_length() if stream != null else 7.1
	_active_duration = _voice_duration + _register_duration + 0.3
	_server_active_timer = _active_duration

	var cam := _active_game_camera()
	if cam == null:
		return

	_showing = true
	_show_elapsed = 0.0
	_register_played = false
	_pop_scale = 0.01
	schemer_pivot.visible = true
	minus_label.visible = false
	_position_in_front_of_camera(cam, 0.0)

	if stream != null:
		voice_player.stream = stream
		voice_player.play()


func _update_active_appearance(delta: float) -> void:
	_show_elapsed += delta
	var cam := _active_game_camera()
	if cam == null or _show_elapsed >= _active_duration:
		_showing = false
		_server_active_timer = 0.0
		_last_ended_msec = Time.get_ticks_msec()
		schemer_pivot.visible = false
		minus_label.visible = false
		return

	# Fire the cash register ka-ching right as the voice clip finishes!
	if not _register_played and _show_elapsed >= _voice_duration:
		_register_played = true
		if register_player.stream != null:
			register_player.play()
		_show_minus_500_banner()
		_spawn_gold_coins(schemer_pivot.global_position)

	var target_s := schemer_scale
	if _show_elapsed < 0.3:
		var t := _show_elapsed / 0.3
		target_s = schemer_scale * (1.0 + sin(t * PI) * 0.2) * t
	elif _show_elapsed > _active_duration - 0.3:
		var t := (_active_duration - _show_elapsed) / 0.3
		target_s = schemer_scale * maxf(t, 0.01)

	_pop_scale = lerpf(_pop_scale, target_s, clampf(delta * 18.0, 0.0, 1.0))
	schemer_pivot.scale = Vector3.ONE * maxf(_pop_scale, 0.01)
	_position_in_front_of_camera(cam, _show_elapsed)


func _position_in_front_of_camera(cam: Camera3D, elapsed: float) -> void:
	var forward := -cam.global_basis.z
	var up := cam.global_basis.y
	var right := cam.global_basis.x
	var bob := sin(elapsed * 5.0) * 0.06
	var sway := sin(elapsed * 3.2) * 0.05
	schemer_pivot.global_position = cam.global_position + forward * distance_from_camera + up * (-0.12 + bob) + right * sway
	schemer_pivot.look_at(cam.global_position, Vector3.UP)
	# Meshy/3D GLB faces +Z forward; flip 180 deg so the Schemer faces directly at the player.
	schemer_pivot.rotate_object_local(Vector3.UP, PI)
	schemer_pivot.rotate_object_local(Vector3.BACK, sin(elapsed * 4.5) * 0.07)


func _show_minus_500_banner() -> void:
	minus_label.visible = true
	minus_label.modulate = Color(1.0, 1.0, 1.0, 1.0)
	minus_label.scale = Vector2(0.5, 0.5)
	var tw := minus_label.create_tween()
	tw.tween_property(minus_label, "scale", Vector2(1.15, 1.15), 0.16).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tw.tween_property(minus_label, "scale", Vector2(1.0, 1.0), 0.12)
	tw.tween_interval(maxf(_register_duration - 0.6, 0.5))
	tw.tween_property(minus_label, "modulate:a", 0.0, 0.45)


func _spawn_gold_coins(origin: Vector3) -> void:
	var parent_node := get_parent()
	if parent_node == null:
		return
	for i in range(10):
		var coin := MeshInstance3D.new()
		coin.mesh = _coin_mesh
		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color(1.0, 0.82, 0.18, 1.0)
		mat.metallic = 0.85
		mat.roughness = 0.2
		mat.emission_enabled = true
		mat.emission = Color(1.0, 0.72, 0.1)
		mat.emission_energy_multiplier = 1.6
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		coin.material_override = mat
		coin.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		parent_node.add_child(coin)
		coin.global_position = origin + Vector3(randf_range(-0.3, 0.3), randf_range(-0.2, 0.3), randf_range(-0.3, 0.3))
		var dir := Vector3(randf_range(-1.2, 1.2), randf_range(0.5, 1.8), randf_range(-1.2, 1.2))
		var dur := randf_range(0.9, 1.6)
		var tw := coin.create_tween().set_parallel(true)
		tw.tween_property(coin, "global_position", coin.global_position + dir, dur)
		tw.tween_property(coin, "rotation", Vector3(randf_range(-8.0, 8.0), randf_range(-8.0, 8.0), randf_range(-8.0, 8.0)), dur)
		tw.tween_property(mat, "albedo_color:a", 0.0, dur)
		tw.chain().tween_callback(coin.queue_free)


func _active_game_camera() -> Camera3D:
	var vp := get_viewport()
	if vp == null:
		return null
	var cam := vp.get_camera_3d()
	if cam == null or cam.name == "MenuCamera":
		return null
	return cam
