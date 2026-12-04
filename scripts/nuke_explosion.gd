class_name NukeExplosion
extends Node3D
## A nuclear blast, run locally on every peer: a blinding flash, a fireball
## that rises into a mushroom cloud, a shock dome and base surge, a rumble and
## screen shake that arrive at the speed of sound, and a cloud that lingers for
## about a minute before it dissolves.
##
## Place it with its origin at sea level under the burst, then add it to the tree.

const CLOUD_SHADER := preload("res://shaders/nuke_cloud.gdshader")
const SHAKE_SHADER := preload("res://shaders/screen_shake.gdshader")
const SPEED_OF_SOUND := 343.0
const LINGER := 70.0  # Seconds before the cloud starts to dissolve.
const DISSOLVE := 20.0

var _t := 0.0
var _puff_mesh := SphereMesh.new()
var _cap_mat: ShaderMaterial
var _stem_mat: ShaderMaterial
var _surge_mat: ShaderMaterial
## Puffs: {node, group, angle, ring (0..1), lift, size, wobble}
var _puffs: Array = []
var _light: OmniLight3D
var _dome: MeshInstance3D
var _dome_mat: StandardMaterial3D
var _overlay: ColorRect
var _overlay_mat: ShaderMaterial
var _rumble: AudioStreamPlayer
var _rumble_started := false


func _ready() -> void:
	top_level = true
	_puff_mesh.radius = 1.0
	_puff_mesh.height = 2.0
	_puff_mesh.radial_segments = 24
	_puff_mesh.rings = 12
	_cap_mat = _cloud_material(0.3)
	_stem_mat = _cloud_material(0.25)
	_surge_mat = _cloud_material(0.2)
	_surge_mat.set_shader_parameter("smoke_light", Color(0.86, 0.84, 0.82))

	var rng := RandomNumberGenerator.new()
	rng.seed = 1945
	# Cap: an outer rolling ring, an inner ring and a domed top.
	for i in 18:
		_add_puff(rng, "cap", TAU * i / 18.0, 0.68, rng.randf_range(-0.12, 0.08), 0.5)
	for i in 10:
		_add_puff(rng, "cap", TAU * (i + 0.5) / 10.0, 0.38, rng.randf_range(0.1, 0.3), 0.55)
	for i in 5:
		_add_puff(rng, "cap", TAU * i / 5.0, 0.12, 0.35, 0.6)
	# Stem: a twisting column of puffs.
	for i in 14:
		_add_puff(rng, "stem", rng.randf() * TAU, rng.randf_range(0.0, 0.4), i / 13.0, 1.0)
	# Base surge: a ring rolling outwards over the water.
	for i in 22:
		_add_puff(rng, "surge", TAU * i / 22.0, rng.randf_range(0.85, 1.0), 0.0, 1.0)

	_light = OmniLight3D.new()
	_light.omni_range = 4000.0
	_light.omni_attenuation = 0.6
	_light.light_color = Color(1.0, 0.92, 0.8)
	_light.light_energy = 0.0
	add_child(_light)

	# Shock (condensation) dome racing outwards in the first second or two.
	_dome = MeshInstance3D.new()
	var dome_mesh := SphereMesh.new()
	dome_mesh.radius = 1.0
	dome_mesh.height = 2.0
	dome_mesh.is_hemisphere = true
	_dome.mesh = dome_mesh
	_dome_mat = StandardMaterial3D.new()
	_dome_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_dome_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_dome_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_dome_mat.disable_fog = true
	_dome_mat.rim_enabled = false
	_dome_mat.albedo_color = Color(1, 1, 1, 0.0)
	_dome.material_override = _dome_mat
	_dome.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_dome)

	# Flash and shake overlay over the whole screen.
	var layer := CanvasLayer.new()
	layer.layer = 90
	add_child(layer)
	_overlay = ColorRect.new()
	_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_overlay_mat = ShaderMaterial.new()
	_overlay_mat.shader = SHAKE_SHADER
	_overlay.material = _overlay_mat
	layer.add_child(_overlay)

	_rumble = AudioStreamPlayer.new()
	_rumble.stream = _make_rumble()
	add_child(_rumble)
	_update(0.0)


func _process(delta: float) -> void:
	_t += delta
	_update(delta)
	if _t > LINGER + DISSOLVE:
		queue_free()


func _update(_delta: float) -> void:
	var t := _t
	# Fireball grows in a fraction of a second, then keeps swelling as it rises.
	var cap_r := 110.0 * (1.0 - exp(-t / 0.4)) + 170.0 * (1.0 - exp(-t / 12.0))
	var cap_h := cap_r * 0.7 + 560.0 * (1.0 - exp(-t / 10.0))
	var stem_r := 22.0 + 30.0 * (1.0 - exp(-t / 8.0))
	var stem_grow := clampf((t - 0.6) / 3.0, 0.0, 1.0)
	var surge_r := 420.0 * (1.0 - exp(-t / 5.0))
	var surge_grow := clampf((t - 0.5) / 2.0, 0.0, 1.0)
	var heat := clampf(exp(-t / 3.5) * 1.15, 0.0, 1.0)
	var fade := 1.0 - clampf((t - LINGER) / DISSOLVE, 0.0, 1.0)

	_cap_mat.set_shader_parameter("heat", heat)
	_cap_mat.set_shader_parameter("glow", exp(-t / 18.0))
	_stem_mat.set_shader_parameter("heat", heat * 0.6)
	_stem_mat.set_shader_parameter("glow", 0.6 * exp(-t / 12.0))
	_surge_mat.set_shader_parameter("heat", heat * 0.15)
	for mat: ShaderMaterial in [_cap_mat, _stem_mat, _surge_mat]:
		mat.set_shader_parameter("fade", fade)

	for p: Dictionary in _puffs:
		var node: MeshInstance3D = p.node
		var wob := sin(t * 0.3 + p.wobble) * 0.06
		match p.group:
			"cap":
				# The ring rolls: outer puffs sit lower and swell more.
				var r: float = cap_r * p.ring * (1.0 + wob)
				var y: float = cap_h + cap_r * p.lift
				node.position = Vector3(cos(p.angle) * r, y, sin(p.angle) * r)
				node.scale = Vector3.ONE * cap_r * p.size * (1.0 + wob)
				node.scale.y *= 0.8
			"stem":
				var top := maxf(cap_h - cap_r * 0.35, 1.0)
				var y: float = top * p.lift * stem_grow
				var twist: float = p.angle + y * 0.004
				var r: float = stem_r * p.ring
				var widen: float = 1.0 + (1.0 - p.lift) * 0.8  # Wider at the foot.
				node.position = Vector3(cos(twist) * r, y, sin(twist) * r)
				node.scale = Vector3(1.0, 1.5, 1.0) * stem_r * widen * maxf(stem_grow, 0.01)
			"surge":
				var r: float = surge_r * p.ring
				node.position = Vector3(cos(p.angle) * r, 12.0 + surge_r * 0.04, sin(p.angle) * r)
				var s := (30.0 + surge_r * 0.12) * maxf(surge_grow, 0.01)
				node.scale = Vector3(s * 1.6, s * 0.7, s * 1.6)

	# Blinding light, then a long orange glow.
	_light.position = Vector3(0, cap_h, 0)
	_light.light_energy = 80.0 * exp(-t / 0.5) + 8.0 * exp(-t / 6.0)
	_light.light_color = Color(1.0, 0.95, 0.85).lerp(Color(1.0, 0.5, 0.15), clampf(t / 3.0, 0.0, 1.0))

	var dome_r := 380.0 * pow(t, 0.6)
	_dome.scale = Vector3.ONE * maxf(dome_r, 0.01)
	_dome_mat.albedo_color.a = 0.35 * clampf(1.0 - t / 2.0, 0.0, 1.0) * clampf(t * 8.0, 0.0, 1.0)
	_dome.visible = t < 2.0

	_update_screen(t)


## Flash now (light is instant); shake and rumble when the sound arrives.
func _update_screen(t: float) -> void:
	var camera := get_viewport().get_camera_3d()
	var distance := 1000.0
	var facing := 0.5
	if camera:
		var to_blast := global_position + Vector3(0, 100, 0) - camera.global_position
		distance = to_blast.length()
		facing = clampf(-camera.global_basis.z.dot(to_blast.normalized()), 0.0, 1.0)
	var near := clampf(2500.0 / (distance + 400.0), 0.0, 1.0)
	var flash := near * (0.45 + 0.55 * facing) * exp(-t / 0.55)
	flash = maxf(flash, near * 0.5 * exp(-t / 2.5))  # Afterglow of the overexposure.

	var arrival := distance / SPEED_OF_SOUND
	var since := t - arrival
	var shake := 0.0
	if since > 0.0:
		if not _rumble_started:
			_rumble_started = true
			_rumble.volume_db = linear_to_db(clampf(1500.0 / (distance + 300.0), 0.15, 1.0))
			_rumble.play()
		shake = clampf(400.0 / (distance + 150.0), 0.12, 1.0) * exp(-since / 1.6) * clampf(since * 10.0, 0.0, 1.0)

	var active := flash > 0.002 or shake > 0.002
	_overlay.visible = active
	if not active:
		return
	var n := Time.get_ticks_msec() * 0.001
	var offset := Vector2(sin(n * 37.0) + sin(n * 61.0) * 0.5, cos(n * 43.0) + sin(n * 71.0) * 0.5)
	_overlay_mat.set_shader_parameter("shake_offset", offset * 0.012 * shake)
	_overlay_mat.set_shader_parameter("shake_angle", sin(n * 29.0) * 0.025 * shake)
	_overlay_mat.set_shader_parameter("flash", clampf(flash, 0.0, 1.0))


func _cloud_material(lumpiness: float) -> ShaderMaterial:
	var mat := ShaderMaterial.new()
	mat.shader = CLOUD_SHADER
	mat.set_shader_parameter("lumpiness", lumpiness)
	return mat


func _add_puff(rng: RandomNumberGenerator, group: String, angle: float, ring: float, lift: float, size: float) -> void:
	var node := MeshInstance3D.new()
	node.mesh = _puff_mesh
	node.material_override = {"cap": _cap_mat, "stem": _stem_mat, "surge": _surge_mat}[group]
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.rotation = Vector3(rng.randf() * TAU, rng.randf() * TAU, 0.0)
	add_child(node)
	_puffs.append({"node": node, "group": group, "angle": angle, "ring": ring,
		"lift": lift, "size": size * rng.randf_range(0.85, 1.15), "wobble": rng.randf() * TAU})


## Eight seconds of synthesized blast: a sharp crack, then a deep rolling rumble.
func _make_rumble() -> AudioStreamWAV:
	var rate := 22050
	var length := rate * 8
	var data := PackedByteArray()
	data.resize(length * 2)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var low := 0.0
	var lower := 0.0
	for i in length:
		var t := float(i) / rate
		var white := rng.randf_range(-1.0, 1.0)
		low += (white - low) * 0.05
		lower += (low - lower) * 0.02
		var crack := white * exp(-t / 0.08) * 0.9
		var rumble := lower * 9.0 * exp(-t / 2.8) * (1.0 + 0.4 * sin(t * 3.1) * sin(t * 1.7))
		var body := low * 2.5 * exp(-t / 0.7)
		var s := clampf(crack + rumble + body, -1.0, 1.0)
		data.encode_s16(i * 2, int(s * 32000.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = rate
	wav.data = data
	return wav
