class_name ShipTurret
extends Node3D
## One main-battery turret: the node turns (traverse) about the turret's pivot
## and its Trunnion child raises the barrels (elevation). Every peer runs this
## from the ship's synced aim point, so the guns move the same for everyone.
##
## Angles: `traverse` is relative to the turret's rest direction (bow for the
## forward turrets, stern for the aft one), positive turning toward the ship's
## +X side. `elevation` is barrels-up.

## Effective shell speed. Picked so 45 degrees reaches max_range with no air drag.
const SHELL_SPEED := 610.0
const GRAVITY := 9.8

@export var max_traverse_deg := 150.0  ## Each way from rest; the superstructure blocks the rest.
@export var traverse_speed_deg := 10.0  ## Degrees per second.
@export var elevation_speed_deg := 8.0
@export var min_elevation_deg := -2.0
@export var max_elevation_deg := 45.0

## +1 if the barrels rest pointing at the bow (+Z), -1 if at the stern.
var facing := 1.0
var traverse := 0.0
var elevation := 0.0
var target_traverse := 0.0
var target_elevation := 0.0
## True when the aim point is outside this turret's arc.
var blocked := false
var trunnion: Node3D


## Builds the turret from the meshes TurretSplitter cut out. Housing vertices
## are relative to the pivot (this node), barrels relative to the trunnion.
func setup(housing: ArrayMesh, barrels: ArrayMesh, trunnion_offset: Vector3, rest_facing: float) -> void:
	facing = rest_facing
	var housing_instance := MeshInstance3D.new()
	housing_instance.name = "Housing"
	housing_instance.mesh = housing
	add_child(housing_instance)

	trunnion = Node3D.new()
	trunnion.name = "Trunnion"
	trunnion.position = trunnion_offset
	add_child(trunnion)
	var barrels_instance := MeshInstance3D.new()
	barrels_instance.name = "Barrels"
	barrels_instance.mesh = barrels
	trunnion.add_child(barrels_instance)

	# The housing turns, so it gets its own moving collision for players on deck.
	if housing.get_surface_count() > 0:
		var body := AnimatableBody3D.new()
		body.name = "HousingBody"
		body.sync_to_physics = false
		body.set_meta("ship", get_parent())
		var shape := CollisionShape3D.new()
		shape.shape = housing.create_trimesh_shape()
		body.add_child(shape)
		add_child(body)


## Turns toward the world-space point (or back to rest if `aiming` is false).
func update_aim(aim_point: Vector3, aiming: bool, delta: float) -> void:
	if aiming:
		var local: Vector3 = (get_parent() as Node3D).global_transform.affine_inverse() * aim_point - position
		var bearing := atan2(local.x, local.z)  # 0 = bow, from the ship's point of view.
		var rest_bearing := 0.0 if facing > 0.0 else PI
		var wanted := wrapf(bearing - rest_bearing, -PI, PI)
		var limit := deg_to_rad(max_traverse_deg)
		blocked = absf(wanted) > limit
		target_traverse = clampf(wanted, -limit, limit)
		var distance := Vector2(local.x, local.z).length()
		target_elevation = elevation_for_range(distance)
	else:
		blocked = false
		target_traverse = 0.0
		target_elevation = 0.0

	traverse = move_toward(traverse, target_traverse, deg_to_rad(traverse_speed_deg) * delta)
	elevation = move_toward(elevation, target_elevation, deg_to_rad(elevation_speed_deg) * delta)
	rotation.y = traverse
	trunnion.rotation.x = -elevation * facing


## True once the guns are pointing where they were told (and could get there).
func on_target() -> bool:
	return not blocked and absf(traverse - target_traverse) < deg_to_rad(0.5) \
			and absf(elevation - target_elevation) < deg_to_rad(0.5)


## Direction the barrels point, relative to the ship's bow (radians, +X side positive).
func ship_bearing() -> float:
	return wrapf(traverse + (0.0 if facing > 0.0 else PI), -PI, PI)


func target_ship_bearing() -> float:
	return wrapf(target_traverse + (0.0 if facing > 0.0 else PI), -PI, PI)


## Where a shell fired now would land on the sea (y = 0), in world space.
func impact_point() -> Vector3:
	var forward := trunnion.global_basis.z * facing
	var flat := Vector3(forward.x, 0.0, forward.z).normalized()
	var origin := trunnion.global_position
	return Vector3(origin.x, 0.0, origin.z) + flat * range_for_elevation(elevation)


static func elevation_for_range(distance: float) -> float:
	return 0.5 * asin(clampf(distance * GRAVITY / (SHELL_SPEED * SHELL_SPEED), 0.0, 1.0))


static func range_for_elevation(angle: float) -> float:
	return SHELL_SPEED * SHELL_SPEED * sin(2.0 * maxf(angle, 0.0)) / GRAVITY


static func max_range() -> float:
	return SHELL_SPEED * SHELL_SPEED / GRAVITY
