extends Node3D
## First-person Hotdog Gun with 3 funny sound variants, recoil animation,
## ketchup/mustard projectiles, and multiplayer-synced damage (kills Karen &
## enemy planes!).

const SHOT_SOUNDS: PackedStringArray = [
	"res://assets/audio/hotdog_shot_1_pop.ogg",
	"res://assets/audio/hotdog_shot_2_squish.ogg",
	"res://assets/audio/hotdog_shot_3_boing.ogg",
]

@export var damage := 25.0
@export var fire_rate := 0.24
@export var max_range := 220.0

@onready var model_pivot: Node3D = $ModelPivot
@onready var shot_player: AudioStreamPlayer3D = $ShotPlayer

var _streams: Array[AudioStream] = []
var _cooldown := 0.0
var _recoil := 0.0
var _base_pos := Vector3.ZERO
var _proj_mesh: CapsuleMesh
var _splat_mesh: SphereMesh


func _ready() -> void:
	_base_pos = model_pivot.position
	for path in SHOT_SOUNDS:
		var s := load(path) as AudioStream
		if s != null:
			_streams.append(s)

	_proj_mesh = CapsuleMesh.new()
	_proj_mesh.radius = 0.055
	_proj_mesh.height = 0.28

	_splat_mesh = SphereMesh.new()
	_splat_mesh.radius = 0.16
	_splat_mesh.height = 0.32
	_splat_mesh.radial_segments = 8
	_splat_mesh.rings = 4


func _process(delta: float) -> void:
	_cooldown = maxf(_cooldown - delta, 0.0)
	if _recoil > 0.0:
		_recoil = maxf(_recoil - delta * 6.5, 0.0)
	model_pivot.position = _base_pos + Vector3(0.0, 0.03 * _recoil, 0.1 * _recoil)
	model_pivot.rotation.x = _recoil * 0.24


## Called by Player when left-clicking on foot. Returns true if a shot was fired.
func try_fire(cam: Camera3D, shooter: CharacterBody3D, peer_id: int) -> bool:
	if _cooldown > 0.0 or not visible:
		return false
	_cooldown = fire_rate

	var from := cam.global_position
	var dir := -cam.global_basis.z
	var to := from + dir * max_range
	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.exclude = [shooter.get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(query)

	var end_pos := to
	var landed_hit := false
	if not hit.is_empty():
		end_pos = hit.position
		var col: Object = hit.collider
		if col != null:
			if col.has_meta("karen"):
				var karen: Object = col.get_meta("karen")
				if karen != null and karen.has_method("take_damage"):
					karen.take_damage(damage, peer_id)
					landed_hit = true
			elif col.has_method("take_damage"):
				col.take_damage(damage, peer_id)
				landed_hit = true
			elif col.has_meta("ship"):
				var ship_obj: Object = col.get_meta("ship")
				if ship_obj != null and ship_obj.has_method("take_damage"):
					ship_obj.take_damage(damage, peer_id)
					landed_hit = true

	var sfx_idx := randi() % maxi(_streams.size(), 1)
	var pitch := randf_range(0.9, 1.15)
	var muzzle := global_transform * Vector3(0.0, 0.04, -0.35)
	_play_shot_fx.rpc(muzzle, end_pos, sfx_idx, pitch, not hit.is_empty())
	return landed_hit


@rpc("any_peer", "call_local", "unreliable")
func _play_shot_fx(muzzle: Vector3, end_pos: Vector3, sfx_idx: int, pitch_scale: float, did_impact: bool) -> void:
	_recoil = 1.0
	if sfx_idx >= 0 and sfx_idx < _streams.size():
		shot_player.stream = _streams[sfx_idx]
		shot_player.pitch_scale = pitch_scale
		shot_player.play()

	var scene_root := get_tree().current_scene
	if scene_root == null:
		return

	# Flying hotdog bolt!
	var bolt := MeshInstance3D.new()
	bolt.mesh = _proj_mesh
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.86, 0.34, 0.18)
	mat.emission_enabled = true
	mat.emission = Color(1.0, 0.72, 0.15)
	mat.emission_energy_multiplier = 1.2
	bolt.material_override = mat
	bolt.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	scene_root.add_child(bolt)
	bolt.global_position = muzzle
	var dist := muzzle.distance_to(end_pos)
	if dist > 0.05:
		bolt.look_at(end_pos, Vector3.UP)
		bolt.rotate_object_local(Vector3.RIGHT, PI * 0.5)
	var travel := clampf(dist / 130.0, 0.04, 0.55)
	var tw := bolt.create_tween()
	tw.tween_property(bolt, "global_position", end_pos, travel)
	tw.tween_callback(func():
		bolt.queue_free()
		if did_impact:
			_spawn_splat(scene_root, end_pos)
	)


func _spawn_splat(parent_node: Node, pos: Vector3) -> void:
	for i in range(4):
		var drop := MeshInstance3D.new()
		drop.mesh = _splat_mesh
		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color(0.95, 0.18, 0.12, 0.9) if (i % 2 == 0) else Color(1.0, 0.82, 0.12, 0.9)
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		drop.material_override = mat
		drop.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		parent_node.add_child(drop)
		drop.global_position = pos
		var dir := Vector3(randf_range(-0.8, 0.8), randf_range(0.1, 0.9), randf_range(-0.8, 0.8))
		var tw := drop.create_tween().set_parallel(true)
		tw.tween_property(drop, "global_position", pos + dir, 0.35)
		tw.tween_property(drop, "scale", Vector3.ONE * 0.2, 0.35)
		tw.tween_property(mat, "albedo_color:a", 0.0, 0.35)
		tw.chain().tween_callback(drop.queue_free)
