class_name NukeMissile
extends Node3D
## A Polaris missile flown locally on every peer: it climbs slowly out of the
## silo, pitches over in a high arc and dives onto the target ship, then
## detonates as a NukeExplosion. The path is a Bezier curve re-aimed every
## frame at the ship's current position, so a moving ship can't escape it.

signal detonated(at: Vector3)

const MODEL := preload("res://assets/models/missile/missile.glb")
## The model stands on its tail at the origin; this centres it.
const MODEL_OFFSET := Vector3(0.0, -4.725, -6.463)
const HALF_LENGTH := 4.725

@export var flight_time := 14.0
## How hard it accelerates: 1 is constant speed, higher starts slower and ends faster.
@export var ease_power := 1.9

var target: Node3D
var _start := Vector3.ZERO
var _t := 0.0
var _last_target := Vector3.ZERO
var _flame: MeshInstance3D
var _flame_light: OmniLight3D
var _trail: GPUParticles3D


func _ready() -> void:
	top_level = true
	_start = global_position
	_last_target = _aim_point()
	var model := MODEL.instantiate() as Node3D
	model.position = MODEL_OFFSET
	add_child(model)
	_build_exhaust()
	_place(0.0)


func _process(delta: float) -> void:
	_t += delta
	var u := clampf(_t / flight_time, 0.0, 1.0)
	_place(pow(u, ease_power))
	_flame.scale = Vector3(1.0, randf_range(0.8, 1.25), 1.0) * randf_range(0.9, 1.1)
	_flame_light.light_energy = randf_range(5.0, 8.0)
	if u >= 1.0:
		_detonate()


func _aim_point() -> Vector3:
	if is_instance_valid(target):
		_last_target = target.global_position + Vector3(0, 25, 0)
	return _last_target


func _place(s: float) -> void:
	var p3 := _aim_point()
	var p0 := _start
	var apex := 0.55 * Vector2(p3.x - p0.x, p3.z - p0.z).length() + 180.0
	var p1 := p0 + Vector3(0, apex, 0)
	var p2 := p3 + Vector3(0, apex * 0.8, 0)
	var position_now := p0.bezier_interpolate(p1, p2, p3, s)
	var tangent := p0.bezier_derivative(p1, p2, p3, maxf(s, 0.001))
	global_position = position_now
	if tangent.length() > 0.001:
		var up := tangent.normalized()
		var side := up.cross(Vector3.FORWARD if absf(up.dot(Vector3.FORWARD)) < 0.95 else Vector3.RIGHT).normalized()
		global_basis = Basis(side, up, side.cross(up)).orthonormalized()


func _detonate() -> void:
	var at := global_position
	var blast := NukeExplosion.new()
	blast.name = "NukeExplosion"
	get_tree().current_scene.add_child(blast)
	blast.global_position = Vector3(at.x, 0.0, at.z)
	detonated.emit(at)
	queue_free()


func _build_exhaust() -> void:
	var tail := Vector3(0, -HALF_LENGTH, 0)

	_flame = MeshInstance3D.new()
	var cone := CylinderMesh.new()
	cone.top_radius = 0.55
	cone.bottom_radius = 0.05
	cone.height = 7.0
	_flame.mesh = cone
	var flame_mat := StandardMaterial3D.new()
	flame_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	flame_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	flame_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	flame_mat.albedo_color = Color(1.0, 0.65, 0.2, 0.9)
	flame_mat.disable_fog = true
	_flame.material_override = flame_mat
	_flame.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var flame_pivot := Node3D.new()
	flame_pivot.position = tail
	add_child(flame_pivot)
	flame_pivot.add_child(_flame)
	_flame.position = Vector3(0, -cone.height * 0.5, 0)

	_flame_light = OmniLight3D.new()
	_flame_light.light_color = Color(1.0, 0.6, 0.25)
	_flame_light.omni_range = 60.0
	_flame_light.position = tail + Vector3(0, -3, 0)
	add_child(_flame_light)

	# Smoke trail, left behind in world space.
	_trail = GPUParticles3D.new()
	_trail.local_coords = false
	_trail.amount = 500
	_trail.lifetime = 9.0
	_trail.fixed_fps = 60
	_trail.visibility_aabb = AABB(Vector3(-4000, -4000, -4000), Vector3(8000, 8000, 8000))
	_trail.position = tail + Vector3(0, -1.5, 0)
	var process := ParticleProcessMaterial.new()
	process.direction = Vector3(0, -1, 0)
	process.spread = 12.0
	process.initial_velocity_min = 4.0
	process.initial_velocity_max = 9.0
	process.gravity = Vector3(0, 0.6, 0)
	process.damping_min = 1.0
	process.damping_max = 2.0
	process.scale_min = 2.5
	process.scale_max = 4.0
	var grow := Curve.new()
	grow.add_point(Vector2(0, 0.4))
	grow.add_point(Vector2(1, 3.5))
	var grow_tex := CurveTexture.new()
	grow_tex.curve = grow
	process.scale_curve = grow_tex
	var ramp := Gradient.new()
	ramp.set_color(0, Color(1.0, 0.85, 0.6, 0.9))
	ramp.set_color(1, Color(0.85, 0.85, 0.85, 0.0))
	ramp.add_point(0.08, Color(0.95, 0.94, 0.92, 0.75))
	var ramp_tex := GradientTexture1D.new()
	ramp_tex.gradient = ramp
	process.color_ramp = ramp_tex
	_trail.process_material = process
	var quad := QuadMesh.new()
	quad.size = Vector2(2, 2)
	quad.material = _puff_sprite_material()
	_trail.draw_pass_1 = quad
	add_child(_trail)


## Soft round billboard used for smoke particles.
static func _puff_sprite_material() -> StandardMaterial3D:
	var gradient := Gradient.new()
	gradient.set_color(0, Color(1, 1, 1, 1))
	gradient.set_color(1, Color(1, 1, 1, 0))
	var tex := GradientTexture2D.new()
	tex.gradient = gradient
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(1.0, 0.5)
	tex.width = 64
	tex.height = 64
	var mat := StandardMaterial3D.new()
	mat.albedo_texture = tex
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	mat.vertex_color_use_as_albedo = true
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	return mat
