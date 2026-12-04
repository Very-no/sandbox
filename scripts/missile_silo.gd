class_name MissileSilo
extends Node3D
## A small island far out at sea with a missile silo on it. Pressing the red
## button (F while looking at it) opens the silo doors and launches a Polaris
## missile at the battleship, which ends in a NukeExplosion.
##
## The host decides whether a launch happens; the launch itself (doors,
## missile flight, explosion) then runs locally on every peer.

const SILO_MODEL := preload("res://assets/models/missile_silo/missile_silo.glb")
## The silo model is in centimetres.
const SILO_SCALE := 0.01
const VOICELINE := preload("res://assets/audio/silo_voiceline_1.mp3")
## Seconds after the explosion before voiceline 1 plays.
const VOICELINE_DELAY := 3.0
## Height of the island's flat top above the node's origin (sea level).
const GROUND_Y := 2.0
## The two halves of the silo hatch in the model, and which way each slides.
const DOOR_NODES := {"Object_34": Vector3(1, 0, 1), "Object_37": Vector3(-1, 0, -1)}
const DOOR_TRAVEL := 4.5
const DOOR_TIME := 2.5
## How long after a launch until the button works again.
const RELOAD_TIME := 45.0

var _busy := false
var _doors: Array = []  # [{node, closed: Vector3 (global), dir: Vector3}]
var _button_cap: MeshInstance3D
var _status_label: Label3D


func _ready() -> void:
	add_to_group("missile_silo")
	_build_island()
	_build_silo()
	_build_button()


## True while a launch is under way or the silo is reloading.
func is_busy() -> bool:
	return _busy


## Anyone asks the host to launch; the host tells every peer to do it.
@rpc("any_peer", "call_local", "reliable")
func request_launch() -> void:
	if not multiplayer.is_server() or _busy:
		return
	_launch.rpc()


@rpc("authority", "call_local", "reliable")
func _launch() -> void:
	if _busy:
		return
	_busy = true
	_status_label.text = "LAUNCHING"
	_status_label.modulate = Color(1, 0.3, 0.2)
	var press := create_tween()
	press.tween_property(_button_cap, "position:y", _button_cap.position.y - 0.04, 0.08)
	press.tween_property(_button_cap, "position:y", _button_cap.position.y, 0.25)
	_move_doors(true)
	_launch_roar()
	await get_tree().create_timer(DOOR_TIME).timeout
	_fire_missile()
	await get_tree().create_timer(30.0).timeout
	_move_doors(false)
	_status_label.text = "RELOADING"
	_status_label.modulate = Color(1, 0.8, 0.2)
	await get_tree().create_timer(RELOAD_TIME - 30.0).timeout
	_busy = false
	_status_label.text = "ARMED"
	_status_label.modulate = Color(1, 1, 1)


func _fire_missile() -> void:
	var missile := NukeMissile.new()
	missile.name = "NukeMissile"
	missile.target = _pick_target()
	missile.detonated.connect(_on_detonated)
	add_child(missile)
	missile.global_position = to_global(Vector3(0, GROUND_Y - 5.5, 0))
	_smoke_burst()


func _on_detonated(_at: Vector3) -> void:
	await get_tree().create_timer(VOICELINE_DELAY).timeout
	_play_voiceline()


## Voiceline 1, heard by everyone wherever they are, a few seconds after the blast.
func _play_voiceline() -> void:
	var player := AudioStreamPlayer.new()
	player.stream = VOICELINE
	add_child(player)
	player.play()
	player.finished.connect(player.queue_free)


func _pick_target() -> Node3D:
	var best: Node3D = null
	for ship: Node3D in get_tree().get_nodes_in_group("ship"):
		if best == null or ship.global_position.distance_to(global_position) < best.global_position.distance_to(global_position):
			best = ship
	return best


func _move_doors(open: bool) -> void:
	for door: Dictionary in _doors:
		var node: Node3D = door.node
		var to: Vector3 = door.closed + door.dir * (DOOR_TRAVEL if open else 0.0)
		var tween := create_tween().set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
		tween.tween_property(node, "global_position", to, DOOR_TIME)


# --- Building the island ----------------------------------------------------

func _build_island() -> void:
	var body := StaticBody3D.new()
	body.name = "Island"
	add_child(body)

	var sand := StandardMaterial3D.new()
	sand.albedo_color = Color(0.82, 0.74, 0.55)
	sand.roughness = 1.0
	var grass := StandardMaterial3D.new()
	grass.albedo_color = Color(0.36, 0.48, 0.24)
	grass.roughness = 1.0
	# A wide sandy cone rising out of the sea, with a grassy plateau on top.
	_add_island_part(body, 36.0, 62.0, 9.0, GROUND_Y - 0.4, sand)
	_add_island_part(body, 30.0, 35.0, 1.0, GROUND_Y - 0.02, grass)


func _add_island_part(body: StaticBody3D, top: float, bottom: float, height: float, top_y: float, material: Material) -> void:
	var mesh := CylinderMesh.new()
	mesh.top_radius = top
	mesh.bottom_radius = bottom
	mesh.height = height
	mesh.radial_segments = 48
	mesh.rings = 1
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = material
	instance.position.y = top_y - height * 0.5
	body.add_child(instance)
	var shape := CollisionShape3D.new()
	shape.shape = mesh.create_convex_shape()
	shape.position = instance.position
	body.add_child(shape)


func _build_silo() -> void:
	var silo := SILO_MODEL.instantiate() as Node3D
	silo.name = "Silo"
	silo.scale = Vector3.ONE * SILO_SCALE
	silo.position.y = GROUND_Y
	add_child(silo)

	var door_meshes: Array = []
	for door_name: String in DOOR_NODES:
		var node := silo.find_child(door_name, true, false) as Node3D
		if node == null:
			push_warning("Missile silo: hatch door %s not found in the model" % door_name)
			continue
		_doors.append({"node": node, "closed": node.global_position,
			"dir": (DOOR_NODES[door_name] as Vector3).normalized()})
		door_meshes.append_array(node.find_children("*", "MeshInstance3D", true, false))

	# Walkable collision for the whole model except the sliding hatch, which
	# gets a flat plate instead (left in place, so nobody falls into the pit).
	var body := StaticBody3D.new()
	body.name = "SiloCollision"
	add_child(body)
	# One concave shape with every triangle already in body space, since the
	# model's parts carry small and uneven scales.
	var faces := PackedVector3Array()
	var to_body := body.global_transform.affine_inverse()
	for mesh_instance: MeshInstance3D in silo.find_children("*", "MeshInstance3D", true, false):
		if mesh_instance in door_meshes or mesh_instance.mesh == null:
			continue
		var xf := to_body * mesh_instance.global_transform
		for v in mesh_instance.mesh.get_faces():
			faces.append(xf * v)
	var concave := ConcavePolygonShape3D.new()
	concave.set_faces(faces)
	var model_shape := CollisionShape3D.new()
	model_shape.shape = concave
	body.add_child(model_shape)
	var hatch := CollisionShape3D.new()
	var plate := BoxShape3D.new()
	plate.size = Vector3(8.0, 0.3, 8.0)
	hatch.shape = plate
	hatch.position = Vector3(0, GROUND_Y - 0.1, 0)
	body.add_child(hatch)


func _build_button() -> void:
	var body := StaticBody3D.new()
	body.name = "LaunchButton"
	body.add_to_group("launch_button")
	body.set_meta("silo", self)
	body.position = Vector3(0, GROUND_Y, 9.5)
	add_child(body)

	var metal := StandardMaterial3D.new()
	metal.albedo_color = Color(0.25, 0.26, 0.28)
	metal.metallic = 0.6
	metal.roughness = 0.5
	var stripes := StandardMaterial3D.new()
	stripes.albedo_color = Color(0.95, 0.75, 0.1)
	var red := StandardMaterial3D.new()
	red.albedo_color = Color(0.85, 0.02, 0.02)
	red.emission_enabled = true
	red.emission = Color(1.0, 0.05, 0.02)
	red.emission_energy_multiplier = 1.5
	red.roughness = 0.3

	var pedestal := MeshInstance3D.new()
	var pedestal_mesh := BoxMesh.new()
	pedestal_mesh.size = Vector3(0.6, 1.0, 0.6)
	pedestal.mesh = pedestal_mesh
	pedestal.material_override = metal
	pedestal.position.y = 0.5
	body.add_child(pedestal)

	var panel := MeshInstance3D.new()
	var panel_mesh := BoxMesh.new()
	panel_mesh.size = Vector3(0.7, 0.05, 0.7)
	panel.mesh = panel_mesh
	panel.material_override = stripes
	panel.position.y = 1.025
	body.add_child(panel)

	_button_cap = MeshInstance3D.new()
	var cap_mesh := CylinderMesh.new()
	cap_mesh.top_radius = 0.17
	cap_mesh.bottom_radius = 0.19
	cap_mesh.height = 0.12
	_button_cap.mesh = cap_mesh
	_button_cap.material_override = red
	_button_cap.position.y = 1.11
	body.add_child(_button_cap)

	var glow := OmniLight3D.new()
	glow.light_color = Color(1, 0.1, 0.05)
	glow.light_energy = 0.6
	glow.omni_range = 2.0
	glow.position.y = 1.3
	body.add_child(glow)

	_status_label = Label3D.new()
	_status_label.text = "ARMED"
	_status_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_status_label.font_size = 48
	_status_label.outline_size = 10
	_status_label.pixel_size = 0.004
	_status_label.position.y = 1.6
	body.add_child(_status_label)

	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(0.7, 1.2, 0.7)
	shape.shape = box
	shape.position.y = 0.6
	body.add_child(shape)


# --- Launch effects ----------------------------------------------------------

## A cloud of exhaust smoke boiling out of the open hatch.
func _smoke_burst() -> void:
	var burst := GPUParticles3D.new()
	burst.one_shot = true
	burst.explosiveness = 0.6
	burst.amount = 160
	burst.lifetime = 7.0
	burst.local_coords = false
	burst.visibility_aabb = AABB(Vector3(-200, -20, -200), Vector3(400, 300, 400))
	burst.position = Vector3(0, GROUND_Y + 1.0, 0)
	var process := ParticleProcessMaterial.new()
	process.direction = Vector3(0, 1, 0)
	process.spread = 80.0
	process.initial_velocity_min = 6.0
	process.initial_velocity_max = 16.0
	process.gravity = Vector3(0, 0.8, 0)
	process.damping_min = 2.0
	process.damping_max = 4.0
	process.scale_min = 3.0
	process.scale_max = 6.0
	var grow := Curve.new()
	grow.add_point(Vector2(0, 0.5))
	grow.add_point(Vector2(1, 3.0))
	var grow_tex := CurveTexture.new()
	grow_tex.curve = grow
	process.scale_curve = grow_tex
	var ramp := Gradient.new()
	ramp.set_color(0, Color(1.0, 0.8, 0.55, 0.9))
	ramp.set_color(1, Color(0.8, 0.8, 0.8, 0.0))
	ramp.add_point(0.1, Color(0.92, 0.9, 0.88, 0.8))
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
	get_tree().create_timer(burst.lifetime + 1.0).timeout.connect(burst.queue_free)


## Rocket roar from the island: rumbling noise that builds and fades away.
func _launch_roar() -> void:
	var rate := 22050
	var length := rate * 10
	var data := PackedByteArray()
	data.resize(length * 2)
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var low := 0.0
	for i in length:
		var t := float(i) / rate
		var white := rng.randf_range(-1.0, 1.0)
		low += (white - low) * 0.12
		# Silent while the doors open, a roar at ignition, then fading away.
		var envelope := 0.0 if t < DOOR_TIME else clampf((t - DOOR_TIME) * 4.0, 0.0, 1.0) * exp(-(t - DOOR_TIME) / 3.0)
		data.encode_s16(i * 2, int(clampf((low * 2.5 + white * 0.15) * envelope, -1.0, 1.0) * 30000.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = rate
	wav.data = data
	var player := AudioStreamPlayer3D.new()
	player.stream = wav
	player.unit_size = 60.0
	player.max_distance = 1500.0
	player.position = Vector3(0, GROUND_Y + 2.0, 0)
	add_child(player)
	player.play()
	player.finished.connect(player.queue_free)
