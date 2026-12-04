class_name WaterVolume
extends Area3D
## A box of swimmable water. The top face of the child BoxShape3D is the water
## surface. Players look these up by group, so any number can be placed.

@onready var _shape_node: CollisionShape3D = $CollisionShape3D


func _ready() -> void:
	add_to_group("water")


## Height of the water surface in world space.
func surface_height() -> float:
	var box := _shape_node.shape as BoxShape3D
	return (_shape_node.global_transform * Vector3(0.0, box.size.y * 0.5, 0.0)).y


## True if the point is inside the water box (horizontally and vertically).
func contains_point(point: Vector3) -> bool:
	var box := _shape_node.shape as BoxShape3D
	var local := _shape_node.global_transform.affine_inverse() * point
	var half := box.size * 0.5
	return absf(local.x) <= half.x and absf(local.y) <= half.y and absf(local.z) <= half.z
