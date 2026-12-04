class_name OilField
extends Node3D
## An offshore oil field: a big black slick on the sea ringed by drilling rigs.
## The first time a ship drives into the slick, voiceline 2 plays for everyone
## and then a giant American flag rises out of the sea in the middle of the
## field, and stays there.
##
## The host notices the ship and tells every peer; players who join later get
## the flag straight away.

const VOICELINE := preload("res://assets/audio/oil_field_voiceline_2.mp3")
const SLICK_SHADER := preload("res://shaders/oil_slick.gdshader")
const FLAG_SHADER := preload("res://shaders/waving_flag.gdshader")

## Radius of the slick. A ship this close to the centre has driven over it.
@export var radius := 130.0
@export var trigger_radius := 110.0
## Where the rigs stand (outside the slick, so ships can sail straight in).
@export var rig_ring := 175.0
@export var flag_height := 150.0
@export var flag_width := 100.0
@export var rise_time := 9.0

var _claimed := false
var _flag: Node3D


func _ready() -> void:
	add_to_group("oil_field")
	_build_slick()
	for i in 5:
		var angle := TAU * (i + 0.3) / 5.0
		_build_rig(Vector3(cos(angle), 0, sin(angle)) * rig_ring * (1.0 + 0.08 * (i % 2)), angle)
	_flag = _build_flag()
	_flag.visible = false
	multiplayer.peer_connected.connect(_on_peer_connected)


func _physics_process(_delta: float) -> void:
	if _claimed or not multiplayer.is_server():
		return
	for ship: Node3D in get_tree().get_nodes_in_group("ship"):
		var offset := ship.global_position - global_position
		if Vector2(offset.x, offset.z).length() < trigger_radius:
			_claim.rpc()
			return


func _on_peer_connected(id: int) -> void:
	if multiplayer.is_server() and _claimed:
		_show_flag_now.rpc_id(id)


@rpc("authority", "call_local", "reliable")
func _claim() -> void:
	if _claimed:
		return
	_claimed = true
	var voice := AudioStreamPlayer.new()
	voice.stream = VOICELINE
	add_child(voice)
	voice.play()
	await voice.finished
	voice.queue_free()
	_raise_flag()


@rpc("authority", "call_local", "reliable")
func _show_flag_now() -> void:
	_claimed = true
	_flag.visible = true
	_flag.position.y = 0.0


## The flag and pole climb out of the sea.
func _raise_flag() -> void:
	_flag.position.y = -flag_height - 5.0
	_flag.visible = true
	var tween := create_tween().set_trans(Tween.TRANS_QUART).set_ease(Tween.EASE_OUT)
	tween.tween_property(_flag, "position:y", 0.0, rise_time)
	_splash()


# --- Building it --------------------------------------------------------------

func _build_slick() -> void:
	var slick := MeshInstance3D.new()
	slick.name = "Slick"
	var plane := PlaneMesh.new()
	plane.size = Vector2.ONE * radius * 2.4
	slick.mesh = plane
	var mat := ShaderMaterial.new()
	mat.shader = SLICK_SHADER
	mat.set_shader_parameter("radius", radius)
	slick.material_override = mat
	slick.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	slick.position.y = -0.3  # Just above the water (at -0.35).
	add_child(slick)


## A small drilling platform: deck on four legs, a lattice derrick, a gas
## flare and a couple of tanks. Solid, so ships bump into it.
func _build_rig(at: Vector3, facing: float) -> void:
	var rig := StaticBody3D.new()
	rig.name = "Rig"
	rig.position = at
	rig.rotation.y = -facing
	add_child(rig)

	var steel := _material(Color(0.42, 0.4, 0.38), 0.7, 0.5)
	var yellow := _material(Color(0.85, 0.65, 0.1), 0.2, 0.6)
	var red := _material(Color(0.6, 0.12, 0.08), 0.2, 0.6)

	var deck_y := 14.0
	for x: float in [-9.0, 9.0]:
		for z: float in [-9.0, 9.0]:
			_add_box(rig, Vector3(x, (deck_y - 8.0) * 0.5, z), Vector3(1.6, deck_y + 8.0, 1.6), steel, true)
	_add_box(rig, Vector3(0, deck_y, 0), Vector3(24, 1.2, 24), yellow, true)
	_add_box(rig, Vector3(-6, deck_y + 3.5, 6), Vector3(7, 6, 7), red, true)  # Living quarters.

	# Lattice derrick: four tapering corner posts with cross braces.
	var base := 4.0
	var top := 1.2
	var height := 32.0
	for corner in 4:
		var a := Vector2(1 if corner % 2 == 0 else -1, 1 if corner < 2 else -1)
		var bottom := Vector3(a.x * base, deck_y + 0.6, a.y * base)
		var peak := Vector3(a.x * top, deck_y + 0.6 + height, a.y * top)
		_add_beam(rig, bottom, peak, 0.35, steel)
	for level in 6:
		var y := deck_y + 0.6 + height * level / 6.0
		var w := lerpf(base, top, float(level) / 6.0)
		for side in 4:
			var p := [Vector3(w, y, w), Vector3(-w, y, w), Vector3(-w, y, -w), Vector3(w, y, -w)]
			_add_beam(rig, p[side], p[(side + 1) % 4], 0.2, steel)

	# Flare boom with a burning gas flame on the end.
	var flare_end := Vector3(18, deck_y + 10, 0)
	_add_beam(rig, Vector3(10, deck_y, 0), flare_end, 0.4, steel)
	var flame := MeshInstance3D.new()
	var flame_mesh := SphereMesh.new()
	flame_mesh.radius = 1.6
	flame_mesh.height = 4.5
	flame.mesh = flame_mesh
	var flame_mat := StandardMaterial3D.new()
	flame_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	flame_mat.albedo_color = Color(1.0, 0.55, 0.1)
	flame.material_override = flame_mat
	flame.position = flare_end + Vector3(0, 2.0, 0)
	rig.add_child(flame)
	var glow := OmniLight3D.new()
	glow.light_color = Color(1.0, 0.5, 0.15)
	glow.light_energy = 3.0
	glow.omni_range = 45.0
	glow.position = flame.position
	rig.add_child(glow)


func _build_flag() -> Node3D:
	var flag := Node3D.new()
	flag.name = "Flag"
	add_child(flag)

	var pole_mat := _material(Color(0.85, 0.86, 0.88), 0.9, 0.25)
	var pole := MeshInstance3D.new()
	var pole_mesh := CylinderMesh.new()
	pole_mesh.top_radius = 0.9
	pole_mesh.bottom_radius = 1.6
	pole_mesh.height = flag_height + 10.0
	pole.mesh = pole_mesh
	pole.material_override = pole_mat
	pole.position.y = (flag_height + 10.0) * 0.5 - 10.0
	flag.add_child(pole)

	var ball := MeshInstance3D.new()
	var ball_mesh := SphereMesh.new()
	ball_mesh.radius = 2.2
	ball_mesh.height = 4.4
	ball.mesh = ball_mesh
	ball.material_override = _material(Color(0.95, 0.75, 0.2), 1.0, 0.2)
	ball.position.y = flag_height + 2.0
	flag.add_child(ball)

	var flag_h := flag_width / 1.9
	var cloth := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.orientation = PlaneMesh.FACE_Z
	plane.size = Vector2(flag_width, flag_h)
	plane.subdivide_width = 60
	plane.subdivide_depth = 30
	# Hoist on the pole at x = 0, top edge at y = 0.
	plane.center_offset = Vector3(flag_width * 0.5, -flag_h * 0.5, 0)
	cloth.mesh = plane
	var mat := ShaderMaterial.new()
	mat.shader = FLAG_SHADER
	mat.set_shader_parameter("flag_texture", ImageTexture.create_from_image(_us_flag_image(950)))
	mat.set_shader_parameter("width", flag_width)
	mat.set_shader_parameter("amplitude", flag_width * 0.04)
	mat.set_shader_parameter("wavelength", flag_width * 0.4)
	cloth.material_override = mat
	cloth.position = Vector3(1.2, flag_height - 1.0, 0)
	flag.add_child(cloth)
	return flag


## The 50-star flag, drawn to its official proportions.
static func _us_flag_image(width: int) -> Image:
	var height := int(width / 1.9)
	var image := Image.create(width, height, true, Image.FORMAT_RGBA8)
	var red := Color(0.698, 0.133, 0.204)
	var white := Color(1, 1, 1)
	var blue := Color(0.235, 0.231, 0.431)
	var stripe := height / 13.0
	for i in 13:
		var y0 := int(round(i * stripe))
		var y1 := int(round((i + 1) * stripe))
		image.fill_rect(Rect2i(0, y0, width, y1 - y0), red if i % 2 == 0 else white)
	var canton_w := int(width * 0.76 / 1.9)
	var canton_h := int(round(7 * stripe))
	image.fill_rect(Rect2i(0, 0, canton_w, canton_h), blue)
	# 9 rows of stars, alternately 6 and 5, on a 12 x 10 grid.
	var star_r := height * 0.0616 / 2.0
	for row in 9:
		var count := 6 if row % 2 == 0 else 5
		for col in count:
			var gx := (col * 2 + (1 if row % 2 == 0 else 2)) * canton_w / 12.0
			var gy := (row + 1) * canton_h / 10.0
			_draw_star(image, Vector2(gx, gy), star_r, white)
	image.generate_mipmaps()
	return image


static func _draw_star(image: Image, centre: Vector2, outer: float, color: Color) -> void:
	var inner := outer * 0.382
	var tip := Vector2(0, outer)
	var notch := Vector2(sin(deg_to_rad(36.0)), cos(deg_to_rad(36.0))) * inner
	var edge := notch - tip
	for y in range(int(centre.y - outer) - 1, int(centre.y + outer) + 2):
		for x in range(int(centre.x - outer) - 1, int(centre.x + outer) + 2):
			var d := Vector2(x + 0.5, y + 0.5) - centre
			d.y = -d.y  # Image y runs down; the star points up.
			if d.length() > outer:
				continue
			# Fold into one half of one of the five points.
			var angle := fposmod(atan2(d.x, d.y), deg_to_rad(72.0))
			angle = absf(angle - deg_to_rad(36.0))
			angle = deg_to_rad(36.0) - angle
			var q := Vector2(sin(angle), cos(angle)) * d.length()
			if edge.cross(q - tip) <= 0.0:
				image.set_pixel(x, y, color)


# --- Helpers -------------------------------------------------------------------

func _material(color: Color, metallic: float, roughness: float) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.metallic = metallic
	mat.roughness = roughness
	return mat


func _add_box(parent: Node3D, at: Vector3, size: Vector3, mat: Material, solid: bool) -> void:
	var box := BoxMesh.new()
	box.size = size
	var mesh := MeshInstance3D.new()
	mesh.mesh = box
	mesh.material_override = mat
	mesh.position = at
	parent.add_child(mesh)
	if solid:
		var shape := CollisionShape3D.new()
		var box_shape := BoxShape3D.new()
		box_shape.size = size
		shape.shape = box_shape
		shape.position = at
		parent.add_child(shape)


## A thin square beam from a to b (visual only).
func _add_beam(parent: Node3D, a: Vector3, b: Vector3, thickness: float, mat: Material) -> void:
	var box := BoxMesh.new()
	box.size = Vector3(thickness, a.distance_to(b), thickness)
	var mesh := MeshInstance3D.new()
	mesh.mesh = box
	mesh.material_override = mat
	parent.add_child(mesh)
	var up := (b - a).normalized()
	var side := up.cross(Vector3.FORWARD if absf(up.dot(Vector3.FORWARD)) < 0.9 else Vector3.RIGHT).normalized()
	mesh.transform = Transform3D(Basis(side, up, side.cross(up)), (a + b) * 0.5)


## White water thrown up where the flag breaks the surface.
func _splash() -> void:
	var burst := GPUParticles3D.new()
	burst.one_shot = true
	burst.explosiveness = 0.3
	burst.amount = 150
	burst.lifetime = 5.0
	burst.local_coords = false
	burst.visibility_aabb = AABB(Vector3(-100, -10, -100), Vector3(200, 120, 200))
	var process := ParticleProcessMaterial.new()
	process.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_RING
	process.emission_ring_axis = Vector3.UP
	process.emission_ring_radius = 4.0
	process.emission_ring_inner_radius = 1.0
	process.emission_ring_height = 0.5
	process.direction = Vector3(0, 1, 0)
	process.spread = 30.0
	process.initial_velocity_min = 12.0
	process.initial_velocity_max = 25.0
	process.gravity = Vector3(0, -9.8, 0)
	process.scale_min = 2.0
	process.scale_max = 4.0
	var ramp := Gradient.new()
	ramp.set_color(0, Color(1, 1, 1, 0.9))
	ramp.set_color(1, Color(1, 1, 1, 0))
	var ramp_tex := GradientTexture1D.new()
	ramp_tex.gradient = ramp
	process.color_ramp = ramp_tex
	burst.process_material = process
	var quad := QuadMesh.new()
	quad.size = Vector2(2, 2)
	quad.material = NukeMissile._puff_sprite_material()
	burst.draw_pass_1 = quad
	add_child(burst)
	burst.emitting = true
	get_tree().create_timer(rise_time + 2.0).timeout.connect(burst.queue_free)
	# Keep spraying while the pole is still coming up.
	var more := create_tween().set_loops(3)
	more.tween_interval(2.0)
	more.tween_callback(burst.restart)
