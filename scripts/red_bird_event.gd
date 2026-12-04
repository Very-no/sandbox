extends Node3D
## Multiplayer-synced Red Bird Rockstar jumpscare event:
## Once per 1-minute window (at a random time chosen by the host), the Red Bird
## Rockstar pops up directly in front of every active player's camera and plays
## a random fart sound from the 11-sound library with a green puff cloud!

const FART_PATHS: PackedStringArray = [
	"res://assets/audio/fart.ogg",
	"res://assets/audio/fart_02_human.ogg",
	"res://assets/audio/fart_03_flatulence.ogg",
	"res://assets/audio/fart_04_flatus.ogg",
	"res://assets/audio/fart_05_aimee.ogg",
	"res://assets/audio/fart_06_clement.ogg",
	"res://assets/audio/fart_07_jjzh.ogg",
	"res://assets/audio/fart_08_gastric.ogg",
	"res://assets/audio/fart_09_triple.ogg",
	"res://assets/audio/fart_10_frt755.ogg",
	"res://assets/audio/fart_11_wet_rumble.ogg",
]

@export var window_seconds := 60.0
@export var min_delay_seconds := 5.0
@export var display_duration := 2.6
@export var max_display_duration := 4.8
@export var distance_from_camera := 2.35
@export var bird_scale := 0.85

@onready var bird_pivot: Node3D = $BirdPivot
@onready var bird_model: Node3D = $BirdPivot/Model
@onready var fart_player: AudioStreamPlayer = $FartPlayer

var _fart_streams: Array[AudioStream] = []
var _last_sound_idx := -1
var _window_elapsed := 0.0
var _trigger_at := 0.0
var _triggered_this_window := false
var _showing := false
var _show_elapsed := 0.0
var _active_duration := 2.6
var _pop_scale := 0.0
var _puff_mesh: SphereMesh


func _ready() -> void:
	bird_pivot.visible = false
	bird_pivot.top_level = true

	for path in FART_PATHS:
		var stream := load(path) as AudioStream
		if stream != null:
			_fart_streams.append(stream)

	_puff_mesh = SphereMesh.new()
	_puff_mesh.radius = 0.28
	_puff_mesh.height = 0.56
	_puff_mesh.radial_segments = 8
	_puff_mesh.rings = 4

	_roll_next_window()


func _roll_next_window() -> void:
	_window_elapsed = 0.0
	_triggered_this_window = false
	var max_delay := maxf(min_delay_seconds + 1.0, window_seconds - max_display_duration - 1.0)
	_trigger_at = randf_range(min_delay_seconds, max_delay)


func _pick_random_sound_index() -> int:
	if _fart_streams.is_empty():
		return -1
	if _fart_streams.size() == 1:
		return 0
	var idx := randi() % _fart_streams.size()
	if idx == _last_sound_idx:
		idx = (idx + 1 + (randi() % (_fart_streams.size() - 1))) % _fart_streams.size()
	_last_sound_idx = idx
	return idx


func _process(delta: float) -> void:
	# Server schedules one random appearance per 1-minute window while players are in-game.
	if multiplayer != null and multiplayer.is_server():
		if get_tree().get_nodes_in_group("player").size() > 0:
			_window_elapsed += delta
			if not _triggered_this_window and _window_elapsed >= _trigger_at:
				_triggered_this_window = true
				var idx := _pick_random_sound_index()
				var pitch := randf_range(0.92, 1.1)
				_trigger_appearance.rpc(idx, pitch)
			if _window_elapsed >= window_seconds:
				_roll_next_window()
		else:
			_window_elapsed = 0.0

	if _showing:
		_update_active_appearance(delta)


## Public helper to trigger the event immediately (host or local test).
func trigger_now() -> void:
	var idx := _pick_random_sound_index()
	var pitch := randf_range(0.92, 1.1)
	if multiplayer != null and multiplayer.is_server():
		_trigger_appearance.rpc(idx, pitch)
	else:
		_trigger_appearance(idx, pitch)


@rpc("authority", "call_local", "reliable")
func _trigger_appearance(sound_idx: int, pitch_scale: float) -> void:
	var cam := _active_game_camera()
	if cam == null:
		return

	_showing = true
	_show_elapsed = 0.0
	_pop_scale = 0.01
	bird_pivot.visible = true
	_position_in_front_of_camera(cam, 0.0)

	if sound_idx >= 0 and sound_idx < _fart_streams.size():
		fart_player.stream = _fart_streams[sound_idx]
	fart_player.pitch_scale = pitch_scale
	fart_player.play()

	var clip_len := fart_player.stream.get_length() / maxf(pitch_scale, 0.5) if fart_player.stream != null else display_duration
	_active_duration = clampf(clip_len + 0.45, display_duration, max_display_duration)
	_spawn_fart_cloud(bird_pivot.global_position, cam.global_basis.z)


func _update_active_appearance(delta: float) -> void:
	_show_elapsed += delta
	var cam := _active_game_camera()
	if cam == null or _show_elapsed >= _active_duration:
		_showing = false
		bird_pivot.visible = false
		return

	# Bouncy pop-in for the first 0.25s, quick shrink-out in the last 0.25s.
	var target_s := bird_scale
	if _show_elapsed < 0.25:
		var t := _show_elapsed / 0.25
		target_s = bird_scale * (1.0 + sin(t * PI) * 0.22) * t
	elif _show_elapsed > _active_duration - 0.25:
		var t := (_active_duration - _show_elapsed) / 0.25
		target_s = bird_scale * maxf(t, 0.01)

	_pop_scale = lerpf(_pop_scale, target_s, clampf(delta * 20.0, 0.0, 1.0))
	bird_pivot.scale = Vector3.ONE * maxf(_pop_scale, 0.01)
	_position_in_front_of_camera(cam, _show_elapsed)


func _position_in_front_of_camera(cam: Camera3D, elapsed: float) -> void:
	var forward := -cam.global_basis.z
	var up := cam.global_basis.y
	var right := cam.global_basis.x
	var bob := sin(elapsed * 14.0) * 0.08
	var sway := cos(elapsed * 10.0) * 0.06
	bird_pivot.global_position = cam.global_position + forward * distance_from_camera + up * (-0.15 + bob) + right * sway
	bird_pivot.look_at(cam.global_position, Vector3.UP)
	# Meshy GLB faces +Z forward; flip 180 deg so the bird stares directly at the player.
	bird_pivot.rotate_object_local(Vector3.UP, PI)
	bird_pivot.rotate_object_local(Vector3.BACK, sin(elapsed * 16.0) * 0.14)


func _active_game_camera() -> Camera3D:
	var vp := get_viewport()
	if vp == null:
		return null
	var cam := vp.get_camera_3d()
	if cam == null or cam.name == "MenuCamera":
		return null
	return cam


func _spawn_fart_cloud(origin: Vector3, away_dir: Vector3) -> void:
	var parent_node := get_parent()
	if parent_node == null:
		return
	for i in range(8):
		var puff := MeshInstance3D.new()
		puff.mesh = _puff_mesh
		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color(0.45, 0.78, 0.22, 0.72)
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		puff.material_override = mat
		puff.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		parent_node.add_child(puff)
		puff.global_position = origin - away_dir * 0.35 + Vector3(randf_range(-0.25, 0.25), randf_range(-0.35, 0.05), randf_range(-0.25, 0.25))
		var drift := Vector3(randf_range(-0.9, 0.9), randf_range(0.2, 1.1), randf_range(-0.9, 0.9)) - away_dir * randf_range(0.3, 1.0)
		var dur := randf_range(0.9, 1.5)
		var tw := puff.create_tween().set_parallel(true)
		tw.tween_property(puff, "global_position", puff.global_position + drift, dur)
		tw.tween_property(puff, "scale", Vector3.ONE * randf_range(2.2, 4.0), dur)
		tw.tween_property(mat, "albedo_color:a", 0.0, dur)
		tw.chain().tween_callback(puff.queue_free)
