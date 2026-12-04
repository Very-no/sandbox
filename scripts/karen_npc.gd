extends Node3D
## Karen NPC sitting on the Battleship deck who constantly complains in
## multiplayer-synced audio loops and glares at nearby players.

const VOICELINE_PATHS: PackedStringArray = [
	"res://assets/audio/karen_1.ogg",
	"res://assets/audio/karen_2.ogg",
	"res://assets/audio/karen_3.ogg",
	"res://assets/audio/karen_4.ogg",
]

@export var min_pause_seconds := 1.8
@export var max_pause_seconds := 4.2
@export var stare_range := 24.0
## Local offset on the Battleship deck so she rides along wherever the ship sails.
@export var deck_offset := Vector3(4.2, 5.8, -104.5)

@onready var visual_pivot: Node3D = $VisualPivot
@onready var voice_player: AudioStreamPlayer3D = $VoicePlayer

var _voicelines: Array[AudioStream] = []
var _last_idx := -1
var _next_line_timer := 2.0
var _talking := false
var _talk_elapsed := 0.0
var _talk_duration := 3.0
var _base_visual_y := 0.0
var _ship: Node3D = null


func _ready() -> void:
	add_to_group("karen_npc")
	_base_visual_y = visual_pivot.position.y
	for path in VOICELINE_PATHS:
		var s := load(path) as AudioStream
		if s != null:
			_voicelines.append(s)
	_next_line_timer = randf_range(1.5, 3.0)
	_attach_to_ship.call_deferred()


func _attach_to_ship() -> void:
	_ship = get_tree().get_first_node_in_group("ship") as Node3D
	if _ship != null:
		global_transform = _ship.global_transform * Transform3D(Basis.IDENTITY, deck_offset)


func _process(delta: float) -> void:
	# Stay planted on the Battleship deck as it sails and turns.
	if _ship == null or not is_instance_valid(_ship):
		_ship = get_tree().get_first_node_in_group("ship") as Node3D
	if _ship != null:
		global_transform = _ship.global_transform * Transform3D(Basis.IDENTITY, deck_offset)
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

	# Angry rant bounce & head-wag while complaining!
	if voice_player.playing or _talking:
		var t := Time.get_ticks_msec() / 1000.0
		visual_pivot.position.y = _base_visual_y + absf(sin(t * 7.5)) * 0.06
		visual_pivot.rotation.z = sin(t * 11.0) * 0.07
		visual_pivot.rotation.x = sin(t * 6.0) * 0.04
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
	if idx < 0 or idx >= _voicelines.size():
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
	# Meshy GLB faces +Z forward, so atan2(x, z) points +Z directly at the player.
	var target_yaw := atan2(local_target.x, local_target.z)
	visual_pivot.rotation.y = lerp_angle(visual_pivot.rotation.y, target_yaw, clampf(delta * 4.5, 0.0, 1.0))
