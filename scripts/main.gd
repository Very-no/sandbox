extends Node3D
## Peer-to-peer multiplayer over ENet: one player hosts, others join by IP.
## The host spawns a player for every peer; the MultiplayerSpawner copies those
## spawns to everyone, and each peer controls its own player.
##
## Quick testing from the command line (after `--`):
##   --host            host straight away
##   --join=<ip>       join that IP straight away

const DEFAULT_PORT := 7777
const MAX_CLIENTS := 8
const PLAYER_SCENE := preload("res://scenes/player.tscn")
const ZERO_SCENE := preload("res://scenes/a6m2_zero.tscn")

@onready var players: Node3D = $Players
@onready var spawner: MultiplayerSpawner = $PlayerSpawner
@onready var spawned_planes: Node3D = $SpawnedPlanes
@onready var plane_spawner: MultiplayerSpawner = $PlaneSpawner
@onready var battleship: Ship = $Battleship

var _plane_spawn_seq := 0
@onready var spawn_point: Marker3D = $Battleship/SpawnPoint
@onready var menu: Control = $UI/Menu
@onready var ip_edit: LineEdit = %IpEdit
@onready var port_edit: LineEdit = %PortEdit
@onready var host_button: Button = %HostButton
@onready var join_button: Button = %JoinButton
@onready var status_label: Label = %StatusLabel


func _ready() -> void:
	spawner.spawn_function = _spawn_player
	plane_spawner.spawn_function = _spawn_plane
	host_button.pressed.connect(host)
	join_button.pressed.connect(join)
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)

	port_edit.text = str(DEFAULT_PORT)
	status_label.text = "Your LAN IP: %s" % ", ".join(_local_ipv4_addresses())
	_add_version_label()

	for arg in OS.get_cmdline_user_args():
		if arg == "--host":
			host.call_deferred()
		elif arg.begins_with("--join="):
			ip_edit.text = arg.get_slice("=", 1)
			join.call_deferred()


func host() -> void:
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_server(_port(), MAX_CLIENTS)
	if err != OK:
		_show_status("Could not host on port %d: %s" % [_port(), error_string(err)])
		return
	multiplayer.multiplayer_peer = peer
	print("Hosting on port %d" % _port())
	menu.hide()
	_add_player(multiplayer.get_unique_id())


func join() -> void:
	var ip := ip_edit.text.strip_edges()
	if ip.is_empty():
		ip = "127.0.0.1"
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_client(ip, _port())
	if err != OK:
		_show_status("Could not connect to %s:%d: %s" % [ip, _port(), error_string(err)])
		return
	multiplayer.multiplayer_peer = peer
	_set_buttons_enabled(false)
	_show_status("Connecting to %s:%d..." % [ip, _port()])


func _on_peer_connected(id: int) -> void:
	if multiplayer.is_server():
		print("Peer %d joined" % id)
		_add_player(id)


func _on_peer_disconnected(id: int) -> void:
	if multiplayer.is_server():
		print("Peer %d left" % id)
		battleship.release_driver(id)
		var player := players.get_node_or_null(str(id))
		if player:
			player.queue_free()


func _on_connected_to_server() -> void:
	print("Connected as peer %d" % multiplayer.get_unique_id())
	menu.hide()


func _on_connection_failed() -> void:
	_leave_game("Connection failed. Check the IP, port and the host's firewall.")


func _on_server_disconnected() -> void:
	_leave_game("The host closed the game.")


## Host only. The spawner runs _spawn_player with the same data on every peer.
func _add_player(id: int) -> void:
	var i := players.get_child_count()
	# Up to 4 per row, 2 m apart, on the flat deck around the spawn point.
	var offset := Vector3((i % 4) * 2.0 - 3.0, 0.0, 2.0 + floori(i / 4.0) * 2.0)
	var spawn_position := spawn_point.global_transform * offset
	spawner.spawn({"id": id, "position": spawn_position})


func _spawn_player(data: Dictionary) -> Node:
	var player := PLAYER_SCENE.instantiate()
	player.name = str(data.id)  # The player script takes its authority from this name.
	player.position = data.position
	return player


## Any peer can press P to spawn a fresh A6M2 Zero in mid-air and immediately fly it.
@rpc("any_peer", "call_local", "reliable")
func request_spawn_plane(peer_id: int, spawn_pos: Vector3, spawn_yaw: float) -> void:
	if not multiplayer.is_server():
		return
	# Don't spawn another plane if this player is already piloting one.
	for ac in get_tree().get_nodes_in_group("aircraft"):
		if ac.get("pilot_id") == peer_id:
			return
	_plane_spawn_seq += 1
	var plane_name := "Zero_%d_%d" % [peer_id, _plane_spawn_seq]
	var plane := plane_spawner.spawn({
		"name": plane_name,
		"position": spawn_pos,
		"yaw": spawn_yaw,
		"airborne": true,
	})
	if plane != null:
		# Defer one frame so MultiplayerSpawner finishes creating the node on clients.
		_enter_spawned_plane.call_deferred(plane, peer_id)


func _enter_spawned_plane(plane: Node, peer_id: int) -> void:
	if is_instance_valid(plane) and plane.has_method("request_enter"):
		plane.request_enter(peer_id)


func _spawn_plane(data: Dictionary) -> Node:
	var plane := ZERO_SCENE.instantiate()
	plane.name = str(data.name)
	plane.position = data.position
	plane.rotation = Vector3(0.0, float(data.yaw), 0.0)
	if data.get("airborne", false) and plane.has_method("start_airborne"):
		plane.start_airborne()
	return plane


func _leave_game(message: String) -> void:
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	for player in players.get_children():
		player.queue_free()
	for plane in spawned_planes.get_children():
		plane.queue_free()
	$MenuCamera.make_current()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	menu.show()
	_set_buttons_enabled(true)
	_show_status(message)


func _show_status(message: String) -> void:
	print(message)
	status_label.text = message


func _set_buttons_enabled(enabled: bool) -> void:
	host_button.disabled = not enabled
	join_button.disabled = not enabled


func _port() -> int:
	var port := port_edit.text.to_int()
	return port if port > 0 and port < 65536 else DEFAULT_PORT


func _local_ipv4_addresses() -> PackedStringArray:
	var result := PackedStringArray()
	for address in IP.get_local_addresses():
		if address.count(".") == 3 and not address.begins_with("127.") and not address.begins_with("169.254."):
			result.append(address)
	return result


## Game version at the top of the screen, always visible. The number is
## application/config/version in project.godot; the git pre-commit hook in
## .githooks bumps it on every commit.
func _add_version_label() -> void:
	var layer := CanvasLayer.new()
	layer.name = "VersionLayer"
	layer.layer = 100
	add_child(layer)
	var label := Label.new()
	label.name = "VersionLabel"
	label.text = "v%s" % ProjectSettings.get_setting("application/config/version", "0.0.0")
	label.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.grow_horizontal = Control.GROW_DIRECTION_BOTH
	label.position.y = 6
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override("font_size", 18)
	label.add_theme_color_override("font_color", Color(1, 1, 1, 0.85))
	label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	label.add_theme_constant_override("outline_size", 5)
	layer.add_child(label)
